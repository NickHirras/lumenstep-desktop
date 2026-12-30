// SPDX-License-Identifier: GPL-2.0-or-later
// The one place that reads the processes. Part of ProcSampler.m, inside a reading (KeptFiles.h).
//
// `stat` is read for every process at every reading. The rest is read only when it can have changed. The
// kernel says to the nanosecond how long all threads of a process have run, without opening a file. Only a
// process that runs can sleep, wake, read, write, open, close, change its owner or its command line. So
// while that clock stands still, its status, io, open files and command are what they were. The exceptions
// are read on their own time: its unit every eighth reading, as others may move it, its swap with it, and
// the time its graphics files count at every reading.

typedef struct {
    char key[128];              // the driver and its client, or the process and file where it names none
    double seconds;
    int fd;
} LACardClient;

// What is known of one process now, whichever snapshot asks.
typedef struct LAProcess {
    struct LAProcess *next;
    int pid, file;              // its stat, kept open, or -1
    unsigned long long start;
    unsigned seen;              // the reading that listed it last
    unsigned long long ran;     // its clock, or 0 when that is unknown
    unsigned long long ranBefore;   // and at the reading before
    // The clock when each was read, or 0.
    unsigned long long statusAt, ioAt, commandAt, filesAt;
    unsigned long long commandSum, unitSum;
    LAProcessFacts *facts;
    const LARecord *before;     // in the snapshot this reading follows
    unsigned long long swap, switches, readBytes, written;
    unsigned int uid;
    BOOL hasSwitches, hasIO;
    unsigned long long commSum; // of the name the kernel gave when the facts were made
    int clientCount;
    LACardClient *clients;
} LAProcess;

enum { ProcessBuckets = 1024 };
static LAProcess *processTable[ProcessBuckets];
static NSMutableDictionary *userNames;
static char *processRoot;       // what the table was read from
static int processList = -1;    // that folder, open
static BOOL processListKept;
static BOOL swapInUse;          // whether anything on the computer is swapped out

static void closeStat(LAProcess *process) {
    if (process->file < 0) return;
    close(process->file);
    process->file = -1;
    LAGiveBack(LAProcessFile);
}
void LACloseProcessFiles(void) {
    for (int i=0; i<ProcessBuckets; i++)
        for (LAProcess *process = processTable[i]; process; process = process->next) closeStat(process);
    if (processList < 0) return;
    close(processList);
    processList = -1;
    if (processListKept) LAGiveBack(LAFolderFile);
}
static void forgetProcess(LAProcess *process) {
    closeStat(process);
    [process->facts release];
    free(process->clients);
    free(process);
}
static void forgetProcesses(void) {
    LACloseProcessFiles();
    for (int i=0; i<ProcessBuckets; i++)
        while (processTable[i]) {
            LAProcess *process = processTable[i];
            processTable[i] = process->next;
            forgetProcess(process);
        }
    [userNames release];
    userNames = nil;
    free(processRoot);
    processRoot = NULL;
}
// Those that the reading did not list have ended.
static void forgetEnded(unsigned reading) {
    for (int i=0; i<ProcessBuckets; i++)
        for (LAProcess **at = &processTable[i]; *at; ) {
            LAProcess *process = *at;
            if (process->seen == reading) { at = &process->next; continue; }
            *at = process->next;
            forgetProcess(process);
        }
}
static LAProcess *findProcess(int pid) {
    LAProcess *process = processTable[(unsigned)pid%ProcessBuckets];
    while (process && process->pid != pid) process = process->next;
    return process;
}
static LAProcess *addProcess(int pid, unsigned long long start) {
    LAProcess *process = calloc(1,sizeof(*process));
    process->pid = pid;
    process->start = start;
    process->file = -1;
    process->uid = UINT_MAX;
    process->next = processTable[(unsigned)pid%ProcessBuckets];
    return processTable[(unsigned)pid%ProcessBuckets] = process;
}
// The number belongs to another process now. Nothing of the old one is left.
static void becomeAnother(LAProcess *process, unsigned long long start) {
    LAProcess *next = process->next;
    int pid = process->pid;
    closeStat(process);
    [process->facts release];
    free(process->clients);
    memset(process,0,sizeof(*process));
    process->next = next;
    process->pid = pid;
    process->start = start;
    process->file = -1;
    process->uid = UINT_MAX;
}

// One small file of a process, in one read.
static ssize_t readProcess(int pid, const char *file, char *buffer, size_t size) {
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/%d/%s", processRoot, pid, file);
    int fd = LAOpenFile(path,0);
    if (fd < 0) return -1;
    ssize_t length = read(fd, buffer, size - 1);
    close(fd);
    buffer[MAX(0, length)] = 0;
    return length;
}
// The number after a line's name in such a file.
static BOOL numberIn(const char *text, const char *name, unsigned long long *value) {
    const char *line = strstr(text, name);
    if (!line) return NO;
    char *end = NULL;
    const char *start = line + strlen(name);
    *value = strtoull(start, &end, 10);
    return end != start;
}

// Reads stat, from the file kept open if there is one. An open file stays with its process: one that ended
// answers ESRCH, or nothing in a recording, whoever has its number now. Then the number is looked up anew.
static ssize_t readStat(LAProcess *known, int pid, char *buffer, size_t size, int *opened) {
    *opened = -1;
    if (known && known->file >= 0) {
        ssize_t length = pread(known->file,buffer,size-1,0);
        if (length > 0) { buffer[length] = 0; return length; }
        closeStat(known);
    }
    char path[PATH_MAX];
    snprintf(path,sizeof(path),"%s/%d/stat",processRoot,pid);
    int fd = LAOpenFile(path,0);
    if (fd < 0) return -1;
    ssize_t length = pread(fd,buffer,size-1,0);
    buffer[MAX(0,length)] = 0;
    if (length > 0 && LAMayKeep(LAProcessFile)) *opened = fd;
    else close(fd);
    return length;
}

typedef struct {
    const char *comm;
    size_t commLength;
    char state;
    int ppid;
    long long nice, threads;
    unsigned long long ticks, start, vsize, rss;
} LAStat;

static BOOL parseStat(char *text, long pageSize, LAStat *out) {
    // A name may hold spaces and parentheses. The last ')' ends it.
    char *open = strchr(text,'('), *close = strrchr(text,')');
    if (!open || !close || close <= open || !close[1] || !close[2]) return NO;
    out->comm = open+1;
    out->commLength = (size_t)(close-open-1);
    out->state = close[2];
    // Fields 4 to 24. Some are negative.
    long long fields[21];
    const char *at = close+3;
    for (int i=0; i<21; i++) {
        while (*at == ' ' || *at == '\n') at++;
        BOOL minus = *at == '-';
        if (minus) at++;
        if (*at < '0' || *at > '9') return NO;
        unsigned long long number = 0;
        while (*at >= '0' && *at <= '9') number = number*10+(unsigned long long)(*at++-'0');
        fields[i] = (long long)(minus ? 0-number : number);
    }
    out->ppid = fields[0] > 0 && fields[0] <= INT_MAX ? (int)fields[0] : 0;
    out->ticks = (unsigned long long)fields[10]+(unsigned long long)fields[11];
    out->nice = MIN(MAX(fields[15],-20LL),19LL);
    out->threads = MIN(MAX(fields[16],0LL),(long long)INT_MAX);
    out->start = (unsigned long long)fields[18];
    out->vsize = (unsigned long long)fields[19];
    out->rss = fields[20] > 0 ? (unsigned long long)fields[20]*(unsigned long long)pageSize : 0;
    return YES;
}

// How long all threads of a process have run, in nanoseconds and never 0, or 0 when it cannot be told. A
// recording has it in a file `clock`.
static unsigned long long ranFor(int pid) {
    if (LAMadeUpProcesses()) {
        char text[64];
        return readProcess(pid,"clock",text,sizeof(text)) > 0 ? strtoull(text,NULL,10)+1 : 0;
    }
    struct timespec ran;
    clockid_t clock = (clockid_t)((~(unsigned int)pid << 3) | 2);   // What clock_getcpuclockid() makes.
    if (clock_gettime(clock,&ran)) return 0;
    return (unsigned long long)ran.tv_sec*1000000000ULL+(unsigned long long)ran.tv_nsec+1;
}

static NSString *userName(unsigned int uid) {
    NSNumber *key = [NSNumber numberWithUnsignedInt:uid];
    NSString *cached = [userNames objectForKey:key];
    if (cached) return cached;
    struct passwd record, *pw = NULL;
    char storage[16384], made[256], fact[32];
    const char *found = NULL;
    if (LAMadeUpProcesses()) {
        snprintf(fact,sizeof(fact),"user %u",uid);
        if (LAReadingFact(fact,made,sizeof(made))) found = made;
    } else {
        getpwuid_r((uid_t)uid,&record,storage,sizeof(storage),&pw);
        if (pw) found = pw->pw_name;
    }
    NSString *name = found ? [NSString stringWithUTF8String:found]
        : [NSString stringWithFormat:@"%u", uid];
    if (!name) return [key stringValue];
    if (!userNames) userNames = [[NSMutableDictionary alloc] init];
    [userNames setObject:name forKey:key];
    return name;
}

// A status longer than `small` holds: an account may be in thousands of groups, named on one line in the
// middle of the file. NULL where it is not longer, and the caller reads what it has. It is bounded well
// above the longest the kernel writes.
static char *readLongStatus(int pid) {
    enum { Most = 1 << 20 };
    char path[PATH_MAX];
    snprintf(path,sizeof(path),"%s/%d/status",processRoot,pid);
    int fd = LAOpenFile(path,0);
    if (fd < 0) return NULL;
    char *text = malloc(Most);
    size_t have = 0;
    ssize_t more;
    while (have < Most-1 && (more = read(fd,text+have,Most-1-have)) > 0) have += (size_t)more;
    close(fd);
    text[have] = 0;
    return text;
}

// The owner, what of it is swapped out, and the main thread's context switches.
static void readStatus(LAProcess *process) {
    char small[4096], *status = small, *longer = NULL;
    process->uid = UINT_MAX;
    process->swap = process->switches = 0;
    process->hasSwitches = NO;
    process->statusAt = 0;
    ssize_t length = readProcess(process->pid,"status",small,sizeof(small));
    if (length <= 0) return;
    if (length == sizeof(small)-1 && (longer = readLongStatus(process->pid))) status = longer;
    // The first line is the name, which may say anything but a line of its own.
    unsigned long long number = 0, vol = 0, nonvol = 0;
    if (numberIn(status,"\nUid:",&number) && number < UINT_MAX) process->uid = (unsigned int)number;
    if (numberIn(status,"\nVmSwap:",&number)) process->swap = number*1024ULL;
    BOOL gotVol = numberIn(status,"\nvoluntary_ctxt_switches:",&vol);
    BOOL gotNonVol = numberIn(status,"\nnonvoluntary_ctxt_switches:",&nonvol);
    process->hasSwitches = gotVol || gotNonVol;
    process->switches = vol+nonvol;
    // The clock stops a moment before the kernel counts the turn that ended. So this is the last word only
    // when the clock stood still since the reading before.
    process->statusAt = process->ran == process->ranBefore ? process->ran : 0;
    free(longer);
}

static void readIO(LAProcess *process) {
    char io[512];
    process->readBytes = process->written = 0;
    process->hasIO = NO;
    process->ioAt = process->ran;
    if (readProcess(process->pid,"io",io,sizeof(io)) <= 0) return;
    BOOL gotRead = numberIn(io,"\nread_bytes:",&process->readBytes);
    BOOL gotWritten = numberIn(io,"\nwrite_bytes:",&process->written);
    process->hasIO = gotRead || gotWritten;
}

// The text of a "name:	value" line without the blanks around it. NO when there is none.
static BOOL fieldValue(const char *from, size_t length, char *value, size_t size) {
    while (length && isspace((unsigned char)*from)) { from++; length--; }
    while (length && isspace((unsigned char)from[length-1])) length--;
    if (!length) return NO;
    snprintf(value,size,"%.*s",(int)length,from);
    return YES;
}

// The time a graphics card worked for one open file. NO when it is not a card's.
static BOOL parseCardFile(const char *text, char driver[64], char client[64], double *seconds) {
    BOOL card = NO;
    *driver = *client = 0;
    *seconds = 0;
    while (*text) {
        const char *newline = strchr(text,'\n');
        size_t length = newline ? (size_t)(newline-text) : strlen(text);
        char line[256];
        size_t kept = MIN(length,sizeof(line)-1);
        memcpy(line,text,kept);
        line[kept] = 0;
        if (!strncmp(line,"drm-driver:",11)) {
            if (fieldValue(line+11,kept-11,driver,64)) card = YES;
        } else if (!strncmp(line,"drm-client-id:",14)) {
            fieldValue(line+14,kept-14,client,64);
        } else if (!strncmp(line,"drm-engine-",11) && strncmp(line+11,"capacity-",9)) {
            const char *colon = strchr(line+11,':');
            double engine = 0;
            if (colon && parseDRMEngineSeconds(colon+1,&engine)) {
                *seconds += engine;
                card = YES;
            }
        }
        if (!newline) break;
        text = newline+1;
    }
    return card;
}

static BOOL readCardFile(LAProcess *process, int fd, LACardClient *client) {
    char name[32], text[4096], driver[64], number[64];
    snprintf(name,sizeof(name),"fdinfo/%d",fd);
    if (readProcess(process->pid,name,text,sizeof(text)) <= 0) return NO;
    if (!parseCardFile(text,driver,number,&client->seconds)) return NO;
    if (*number) snprintf(client->key,sizeof(client->key),"%s:%s",driver,number);
    else snprintf(client->key,sizeof(client->key),"%d:fd:%d",process->pid,fd);
    client->fd = fd;
    return YES;
}

// Which of its open files are a graphics card's, one for each client of the card.
static void findCardFiles(LAProcess *process) {
    enum { MostFiles = 512, MostClients = 16 };
    process->filesAt = process->ran ?: 1;
    process->clientCount = 0;
    char path[PATH_MAX], target[128];
    snprintf(path,sizeof(path),"%s/%d/fd",processRoot,process->pid);
    int folder = LAOpenFile(path,O_DIRECTORY);
    DIR *files = folder < 0 ? NULL : fdopendir(folder);
    if (!files) {
        if (folder >= 0) close(folder);
        return;
    }
    struct dirent *item;
    for (int looked = 0; looked < MostFiles && process->clientCount < MostClients && (item = readdir(files)); ) {
        if (!isdigit((unsigned char)item->d_name[0])) continue;
        looked++;
        int fd = atoi(item->d_name);
        snprintf(path,sizeof(path),"%s/%d/fd/%d",processRoot,process->pid,fd);
        ssize_t length = readlink(path,target,sizeof(target)-1);
        if (length < 9 || memcmp(target,"/dev/dri/",9)) continue;
        LACardClient client;
        if (!readCardFile(process,fd,&client)) continue;
        BOOL twice = NO;
        for (int i=0; i<process->clientCount; i++) twice |= !strcmp(process->clients[i].key,client.key);
        if (twice) continue;
        if (!process->clients) process->clients = malloc(MostClients*sizeof(LACardClient));
        process->clients[process->clientCount++] = client;
    }
    closedir(files);
}

// Every reading asks each of them how long the card worked. One that is a card's no longer has us look again.
static void readCardFiles(LAProcess *process) {
    for (int i=0; i<process->clientCount; i++)
        if (!readCardFile(process,process->clients[i].fd,&process->clients[i])) {
            findCardFiles(process);
            return;
        }
}

static const unsigned long long SumStart = 14695981039346656037ULL;
static unsigned long long sumOfBytes(const char *bytes, size_t length, unsigned long long sum) {
    for (size_t i=0; i<length; i++) sum = (sum ^ (unsigned char)bytes[i])*1099511628211ULL;
    return sum;
}

static LAProcessFacts *newFacts(int pid, unsigned long long start, unsigned int uid, NSString *user,
                                NSString *name, NSString *command, NSString *group, NSString *unit) {
    LAProcessFacts *facts = [[LAProcessFacts alloc] init];
    facts->pid = pid;
    facts->start = start;
    facts->uid = uid;
    facts->user = [user copy];
    facts->name = [name copy];
    facts->commandLine = [command copy];
    facts->appGroup = [group copy];
    facts->cgroupUnit = [unit copy];
    return facts;
}
static void setFacts(LAProcess *process, LAProcessFacts *facts) {
    [process->facts release];
    process->facts = facts;
}

// What a process was started as stays the same, unless it becomes another program or moves to another
// unit. Strings are made only when the kernel says something else than the last time.
static void readNames(LAProcess *process, const LAStat *stat) {
    if (!process->facts) setFacts(process,newFacts(process->pid,process->start,UINT_MAX,nil,nil,nil,nil,nil));
    LAProcessFacts *old = process->facts;
    unsigned long long comm = sumOfBytes(stat->comm,stat->commLength,SumStart);
    BOOL renamed = !old->named || comm != process->commSum;
    NSString *name = old->name, *command = old->commandLine;
    if (renamed || !process->ran || process->commandAt != process->ran) {
        char text[1024];
        ssize_t length = readProcess(process->pid,"cmdline",text,sizeof(text));
        // During execve(), stat's comm updates briefly before mm->arg_start is set.
        BOOL expected = stat->vsize > 0 && stat->state != 'Z' && stat->state != 'X';
        for (int tries = 0; !length && expected && tries < 4; tries++) {
            usleep(500);
            length = readProcess(process->pid,"cmdline",text,sizeof(text));
        }
        process->commandAt = length > 0 || !expected ? process->ran : 0;
        unsigned long long sum = sumOfBytes(text,(size_t)MAX(0,length),SumStart);
        if (renamed || sum != process->commandSum) {
            process->commandSum = sum;
            name = processName(stat->comm,stat->commLength);
            command = nil;
            if (length > 0) {
                BOOL cut = length == (ssize_t)sizeof(text)-1, shortened = stat->commLength >= 15;
                while (length > 0 && text[length-1] == '\0') length--;
                text[length] = '\0';
                // The whole of a name that was cut is in the program it was started
                // as, or in the script that program reads.
                char *program = text, *script = text+strlen(text)+1;
                for (int n=0; shortened && n<2; n++) {
                    char *word = n ? script : program;
                    if (word >= text+length) break;
                    char *slash = strrchr(word,'/');
                    NSString *whole = processName(slash ? slash+1 : word,strlen(slash ? slash+1 : word));
                    if ([whole length] <= 64 && [whole hasPrefix:name]) { name = whole; break; }
                }
                for (ssize_t i = 0; i < length; i++) if (text[i] == '\0') text[i] = ' ';
                command = readableText(text,(size_t)length,cut);
            }
        }
        process->commSum = comm;
    }
    // Others may move a process to another unit while it sleeps.
    char text[512];
    ssize_t length = readProcess(process->pid,"cgroup",text,sizeof(text));
    unsigned long long sum = sumOfBytes(text,(size_t)MAX(0,length),SumStart);
    BOOL same = old->named && sum == process->unitSum;
    process->unitSum = sum;
    if (same && name == old->name && command == old->commandLine) return;
    NSString *unit = same ? old->cgroupUnit : length > 0 ? unitIn(text) : nil;
    NSString *group = deriveAppGroup(unit,name);
#define EQUAL(a,b) ((a) == (b) || [(a) isEqual:(b)])
    if (old->named && EQUAL(name,old->name) && EQUAL(command,old->commandLine) &&
        EQUAL(unit,old->cgroupUnit) && EQUAL(group,old->appGroup)) return;
#undef EQUAL
    LAProcessFacts *facts = newFacts(process->pid,process->start,old->uid,old->user,
        name,command,group,unit);
    facts->named = YES;
    setFacts(process,facts);
}

static unsigned int since32(unsigned long long now, unsigned long long then) {
    return (unsigned int)MIN(now-then,(unsigned long long)UINT_MAX);
}

// Reads what this reading needs of one process and has a record of it in `now`. `me` is who asks.
static void lookAt(LAProcess *process, const LAStat *stat, LANeeds needs, NSUInteger turn, unsigned int me,
                   LARecord *now) {
    const LARecord *before = process->before;
    LAProcessFacts *old = process->facts;
    // Read the clock first: what happens after it moves it on, and is read the next time.
    process->ranBefore = process->ran;
    process->ran = needs & (LANeedActivity|LANeedCommands) ? ranFor(process->pid) : 0;
    BOOL kept = old && process->commSum == sumOfBytes(stat->comm,stat->commLength,SumStart);
    BOOL again = !before || (turn+(NSUInteger)process->pid)%8 == 0 || !old ||
        !(kept || sameName(old->name,processName(stat->comm,stat->commLength),stat->commLength));

    now->ppid = stat->ppid;
    now->state = stat->state;
    now->nice = (short)stat->nice;
    now->threads = (int)MAX(1LL,stat->threads);
    now->cpuTicks = stat->ticks;
    now->vsize = stat->vsize;
    now->rss = stat->rss;
    if (before) {
        now->has |= LAWasThere;
        if (stat->ticks > before->cpuTicks) now->cpuSpent = since32(stat->ticks,before->cpuTicks);
    }

    unsigned int uid = UINT_MAX;
    if (needs & LANeedActivity) {
        BOOL moved = !process->ran || process->statusAt != process->ran;
        // Others may swap out what a sleeping process holds.
        if (moved || !before || (again && (swapInUse || process->swap))) readStatus(process);
        uid = process->uid;
        now->has |= LAHasActivity;
        if (before && before->has & LAHasActivity) now->has |= LAHasPower;
        now->swap = process->swap;
        now->switches = process->switches;
        if (process->hasSwitches) now->has |= LAHasSwitches;
        if (process->hasSwitches && before && before->has & LAHasSwitches && now->switches > before->switches)
            now->switchesSince = since32(now->switches,before->switches);
        if (uid == me) {
            if (!process->ran || process->ioAt != process->ran) readIO(process);
            if (process->hasIO) {
                now->has |= LAHasIO;
                now->readBytes = process->readBytes;
                now->written = process->written;
                if (before && before->has & LAHasIO) {
                    now->has |= LAHasIORate;
                    if (now->readBytes > before->readBytes) now->readSince = now->readBytes-before->readBytes;
                    if (now->written > before->written) now->writtenSince = now->written-before->written;
                }
            }
            if (!process->filesAt || (again && (!process->ran || process->filesAt != process->ran))) findCardFiles(process);
            else readCardFiles(process);
        } else process->clientCount = 0;
    }

    if (needs & LANeedCommands) {
        if (again || !old->named) readNames(process,stat);
    } else if (!old || old->named || !kept) {
        // Without its command only the kernel's short name is known.
        NSString *name = processName(stat->comm,stat->commLength);
        setFacts(process,newFacts(process->pid,process->start,UINT_MAX,nil,name,nil,nil,nil));
        process->commSum = sumOfBytes(stat->comm,stat->commLength,SumStart);
        process->commandAt = 0;
    }
    old = process->facts;
    BOOL owned = needs & LANeedActivity;
    if (old->uid != uid || !old->user != !owned) {
        LAProcessFacts *facts = newFacts(process->pid,process->start,uid,
            !owned ? nil : uid == UINT_MAX ? @"Unknown" : userName(uid),
            old->name,old->commandLine,old->appGroup,old->cgroupUnit);
        facts->named = old->named;
        setFacts(process,facts);
    }
    now->facts = process->facts;
}

// One client of a graphics card and a process that has it open.
typedef struct { const LACardClient *client; NSUInteger process; BOOL owns; } LACardClaim;
