// SPDX-License-Identifier: GPL-2.0-or-later
// What the readings leave behind. Part of ProcSampler.m.
//
// A snapshot is a list of records, one to a process. A record is written once and never changed, so the
// next snapshot points at the same one for a process that did nothing. Records hold what the kernel
// counts. The figures a person sees are worked out from them when asked for, in figuresOf().

// What a process is called and belongs to. It stays the same for hours, and every record shares it.
@interface LAProcessFacts : NSObject {
@public
    int pid;
    unsigned int uid;       // UINT_MAX when it is not known
    unsigned long long start;
    NSString *user, *name, *commandLine, *appGroup, *cgroupUnit;
    BOOL named;             // its command and its unit were read
    NSString *groupKey;     // the app group in lower case, once the outline asked. Main thread only.
}
@end
@implementation LAProcessFacts
- (void)dealloc {
    [user release];
    [name release];
    [commandLine release];
    [appGroup release];
    [cgroupUnit release];
    [groupKey release];
    [super dealloc];
}
@end

enum {
    LAWasThere = 1,         // in the snapshot before
    LAHasActivity = 2,      // its status, and its owner's, were asked for
    LAHasPower = 4,         // and in the snapshot before too
    LAHasIO = 8, LAHasIORate = 16, LAHasSwitches = 32, LAHasGPU = 64, LAHasGPURate = 128,
};

typedef struct LARecord {
    LAProcessFacts *facts;  // held by the page the record is on
    unsigned long long cpuTicks, vsize, rss, swap, readBytes, written, switches;
    // How much of each came since the snapshot before. A year of ticks fits in 32 bits.
    unsigned long long readSince, writtenSince;
    unsigned int cpuSpent, switchesSince;
    double gpuSeconds, gpuSince;
    int ppid, threads;
    short nice, has;
    char state;
} LARecord;

typedef struct LAPage {
    struct LAPage *before;
    NSUInteger used, room;
    LARecord records[];
} LAPage;

// Where the snapshots of a few minutes keep their records. It goes when the last of them does.
enum { SnapshotsToPages = 30 };
@interface LAPages : NSObject {
@public
    LAPage *last;
    NSUInteger snapshots;
}
@end
@implementation LAPages
- (void)dealloc {
    while (last) {
        LAPage *page = last;
        last = page->before;
        for (NSUInteger i=0; i<page->used; i++) [page->records[i].facts release];
        free(page);
    }
    [super dealloc];
}
@end

static const LARecord *keepRecord(LAPages *pages, const LARecord *record, NSUInteger processes) {
    LAPage *page = pages->last;
    if (!page || page->used == page->room) {
        NSUInteger room = page ? 32+processes/8 : processes+16;
        page = malloc(sizeof(*page)+room*sizeof(LARecord));
        page->before = pages->last;
        page->used = 0;
        page->room = room;
        pages->last = page;
    }
    LARecord *kept = &page->records[page->used++];
    memcpy(kept,record,sizeof(*kept));
    [kept->facts retain];
    return kept;
}
