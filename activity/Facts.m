// SPDX-License-Identifier: GPL-2.0-or-later
#import "Facts.h"
#import "ProcessSource.h"
#include <arpa/inet.h>
#include <dirent.h>
#include <limits.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <unistd.h>

enum { MostFiles = 8192, MostAncestors = 6, MostLines = 20000 };

@implementation LAPort
- (void)dealloc { [address release]; [super dealloc]; }
- (BOOL)datagram { return datagram; }
- (int)number { return number; }
- (LAReach)reach { return reach; }
- (NSString *)address { return address; }
- (NSComparisonResult)compare:(LAPort *)other {
    if (number != other->number) return number < other->number ? NSOrderedAscending : NSOrderedDescending;
    if (datagram != other->datagram) return datagram ? NSOrderedDescending : NSOrderedAscending;
    return [address ?: @"" compare:other->address ?: @""];
}
// Listening at every address covers listening at one.
- (NSString *)key { return [NSString stringWithFormat:@"%d %d %@",datagram,number,address ?: (reach == LAReachAny ? @"*" : @"here")]; }
@end

@implementation LADetailFacts
- (void)dealloc { [ancestors release]; [ports release]; [service release]; [super dealloc]; }
- (NSArray *)ancestors { return ancestors; }
- (NSString *)service { return service; }
- (NSArray *)ports { return ports; }
- (unsigned long long)heldBytes { return heldBytes; }
- (NSUInteger)heldFiles { return heldFiles; }
@end

// Files in memory: they take no room on a disk, and programs delete them at once on purpose.
static BOOL inMemory(const char *path) {
    struct statfs where;
    if (statfs(path,&where)) return YES;
    return where.f_type == 0x01021994 /* tmpfs, memory files */ || where.f_type == 0x858458f6 /* ramfs */ ||
        where.f_type == 0x958458f6 /* hugetlbfs */;
}

// Looks at each open file of a process once: sockets go to `sockets` by their number, and deleted files to
// `held` by their disk and number there, with the room they take.
static void lookInto(int pid, NSMutableSet *sockets, NSMutableDictionary *held) {
    char folder[PATH_MAX], path[PATH_MAX+280], link[64];
    snprintf(folder,sizeof(folder),"%s/%d/fd",LAProcessRoot(),pid);
    DIR *files = opendir(folder);
    if (!files) return;
    struct dirent *entry;
    for (int seen = 0; seen < MostFiles && (entry = readdir(files)); seen++) {
        if (entry->d_name[0] == '.') continue;
        snprintf(path,sizeof(path),"%s/%s",folder,entry->d_name);
        ssize_t length = readlink(path,link,sizeof(link)-1);
        unsigned long number;
        if (length > 0 && (link[length] = 0, sscanf(link,"socket:[%lu]",&number) == 1)) {
            [sockets addObject:[NSNumber numberWithUnsignedLong:number]];
            continue;
        }
        struct stat about;
        // The name is what was deleted, so the count of names tells, and no word the kernel adds to one.
        if (stat(path,&about) || !S_ISREG(about.st_mode) || about.st_nlink || inMemory(path)) continue;
        [held setObject:[NSNumber numberWithUnsignedLongLong:(unsigned long long)about.st_blocks*512]
                 forKey:[NSString stringWithFormat:@"%llu:%llu",(unsigned long long)about.st_dev,(unsigned long long)about.st_ino]];
    }
    closedir(files);
}

// An address as the kernel lists it: the bytes in groups of four, each group in this computer's order.
static LAPort *portOf(const char *hex, unsigned number, BOOL datagram) {
    size_t digits = strlen(hex);
    unsigned char bytes[16] = {0};
    if (digits != 8 && digits != 32) return nil;
    for (size_t group = 0; group < digits/8; group++) {
        char part[9];
        memcpy(part,hex+group*8,8); part[8] = 0;
        uint32_t value = (uint32_t)strtoul(part,NULL,16);
        memcpy(bytes+group*4,&value,4);
    }
    LAPort *port = [[LAPort new] autorelease];
    port->datagram = datagram;
    port->number = (int)number;
    static const unsigned char none[16] = {0}, here[16] = {0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1},
        mapped[12] = {0,0,0,0,0,0,0,0,0,0,0xff,0xff};
    const unsigned char *four = digits == 8 ? bytes : !memcmp(bytes,mapped,12) ? bytes+12 : NULL;
    if (four ? !memcmp(four,none,4) : !memcmp(bytes,none,16)) port->reach = LAReachAny;
    else if (four ? four[0] == 127 : !memcmp(bytes,here,16)) port->reach = LAReachHere;
    else {
        char text[INET6_ADDRSTRLEN] = "";
        inet_ntop(four ? AF_INET : AF_INET6,four ?: bytes,text,sizeof(text));
        port->reach = LAReachOne;
        port->address = [[NSString alloc] initWithUTF8String:text];
    }
    return port;
}

// The ports that the sockets wait on, from the lists of the network the process is in, which need not be this
// program's own: a container has another.
static void readPorts(int pid, NSSet *sockets, NSMutableDictionary *found) {
    static const char *lists[] = {"tcp","tcp6","udp","udp6"};
    for (int which = 0; which < 4; which++) {
        char path[PATH_MAX], line[512];
        snprintf(path,sizeof(path),"%s/%d/net/%s",LAProcessRoot(),pid,lists[which]);
        FILE *file = fopen(path,"r");
        if (!file) continue;
        BOOL datagram = which > 1;
        for (int read = 0; read < MostLines && fgets(line,sizeof(line),file); read++) {
            char local[40], remote[40];
            unsigned port, far, state;
            unsigned long number;
            if (sscanf(line," %*d: %39[0-9A-Fa-f]:%x %39[0-9A-Fa-f]:%x %x %*s %*s %*s %*s %*s %lu",
                       local,&port,remote,&far,&state,&number) != 6 || !port) continue;
            // A stream waits when it listens. A datagram socket waits when it has a port and no one partner.
            if (datagram ? far != 0 : state != 0x0A) continue;
            if (![sockets containsObject:[NSNumber numberWithUnsignedLong:number]]) continue;
            LAPort *one = portOf(local,port,datagram);
            if (one) [found setObject:one forKey:[one key]];
        }
        fclose(file);
    }
}

// "name.service" from a unit of the system or of an account. What a session or an app runs in is none.
static NSString *serviceOf(NSString *unit) {
    if (![unit hasSuffix:@".service"] || [unit hasPrefix:@"user@"] || [unit isEqual:@"init.scope"]) return nil;
    return unit;
}

LADetailFacts *LAFactsOf(LAProcSampler *sample, LAProcessEntry *row) {
    if (!row) return nil;
    LADetailFacts *facts = [[LADetailFacts new] autorelease];
    NSMutableDictionary *byNumber = [NSMutableDictionary dictionary];
    for (LAProcessEntry *each in [sample processes])
        [byNumber setObject:each forKey:[NSNumber numberWithInt:[each pid]]];
    LAProcessEntry *lead = [byNumber objectForKey:[NSNumber numberWithInt:[row pid]]] ?: row;

    NSMutableArray *names = [NSMutableArray array];
    int parent = [lead ppid];
    // A number used again could lead in a circle, so the way up has an end.
    for (int steps = 0; parent > 1 && steps < MostAncestors; steps++) {
        LAProcessEntry *above = [byNumber objectForKey:[NSNumber numberWithInt:parent]];
        if (!above || ![[above name] length]) break;
        [names addObject:[above name]];
        parent = [above ppid];
    }
    facts->ancestors = [names copy];
    facts->service = [serviceOf([lead cgroupUnit]) copy];

    NSArray *members = [row isGroup] && [[row groupMemberPIDs] count] ? [row groupMemberPIDs]
        : [NSArray arrayWithObject:[NSNumber numberWithInt:[row pid]]];
    NSMutableDictionary *held = [NSMutableDictionary dictionary], *ports = [NSMutableDictionary dictionary];
    for (NSNumber *member in members) {
        NSMutableSet *sockets = [NSMutableSet set];
        lookInto([member intValue],sockets,held);
        if ([sockets count]) readPorts([member intValue],sockets,ports);
    }
    // One that waits at every address needs no line for each address as well.
    for (LAPort *port in [ports allValues])
        if (port->reach != LAReachAny &&
            [ports objectForKey:[NSString stringWithFormat:@"%d %d *",port->datagram,port->number]])
            [ports removeObjectForKey:[port key]];
    facts->ports = [[[ports allValues] sortedArrayUsingSelector:@selector(compare:)] copy];
    for (NSNumber *room in [held allValues]) facts->heldBytes += [room unsignedLongLongValue];
    facts->heldFiles = [held count];
    return facts;
}
