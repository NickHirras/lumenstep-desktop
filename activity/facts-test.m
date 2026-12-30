// SPDX-License-Identifier: GPL-2.0-or-later
// What Details looks up of a process (Facts.m) and the words for it (Figures.m), with processes of the test's
// own that listen, hold deleted files and cannot be looked into. activity/facts-test runs it in a network of
// its own that has two made-up addresses.
#define _GNU_SOURCE
#import "Facts.h"
#import "Figures.h"
#include <arpa/inet.h>
#include <assert.h>
#include <fcntl.h>
#include <net/if.h>
#include <netinet/in.h>
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <linux/capability.h>
#include <signal.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

static LAProcSampler *reading;
static LAProcessEntry *find(int pid) {
    reading = [[[LAProcSampler alloc] init] autorelease];
    NSArray *items = [reading filteredProcessesWithScope:LAFilterAll
        query:[NSString stringWithFormat:@"pid:%d",pid] sortBy:LASortByCPU ascending:NO];
    if ([items count] != 1) { printf("no row for process %d\n",pid); abort(); }
    return [items objectAtIndex:0];
}
static NSString *field(NSArray *fields, NSString *key) {
    for (NSUInteger i = 2; i+1 < [fields count]; i += 2)
        if ([[fields objectAtIndex:i] isEqual:key]) return [fields objectAtIndex:i+1];
    return nil;
}

static int waitsOn(int family, int kind, const char *address, int *number) {
    int one = 1, made = socket(family,kind,0);
    assert(made >= 0);
    socklen_t length;
    if (family == AF_INET6) {
        struct sockaddr_in6 at = {.sin6_family = AF_INET6};
        assert(!setsockopt(made,IPPROTO_IPV6,IPV6_V6ONLY,&one,sizeof(one)));
        assert(inet_pton(AF_INET6,address,&at.sin6_addr) == 1);
        at.sin6_port = htons(*number);
        if (bind(made,(struct sockaddr *)&at,sizeof(at))) { perror(address); abort(); }
        length = sizeof(at); getsockname(made,(struct sockaddr *)&at,&length);
        *number = ntohs(at.sin6_port);
    } else {
        struct sockaddr_in at = {.sin_family = AF_INET};
        assert(inet_pton(AF_INET,address,&at.sin_addr) == 1);
        at.sin_port = htons(*number);
        if (bind(made,(struct sockaddr *)&at,sizeof(at))) { perror(address); abort(); }
        length = sizeof(at); getsockname(made,(struct sockaddr *)&at,&length);
        *number = ntohs(at.sin_port);
    }
    if (kind == SOCK_STREAM) assert(!listen(made,4));
    return made;
}

// A deleted file of that many bytes, which this process goes on holding.
static int deleted(const char *folder, size_t bytes) {
    char path[512];
    snprintf(path,sizeof(path),"%s/facts-XXXXXX",folder);
    int file = mkstemp(path);
    assert(file >= 0);
    char *block = calloc(1,65536);
    memset(block,'x',65536);
    for (size_t done = 0; done < bytes; done += 65536) assert(write(file,block,65536) == 65536);
    free(block);
    assert(!fsync(file) && !unlink(path));
    return file;
}

enum { Local, Any, Datagram, One, Six, Ports };

// What the made-up job does: it tells its ports through `tell` and stays until `stay` closes.
static void job(int tell, int stay, BOOL closed) {
    prctl(PR_SET_NAME,"made-up-job");
    int ports[Ports] = {0};
    waitsOn(AF_INET,SOCK_STREAM,"127.0.0.1",&ports[Local]);
    waitsOn(AF_INET,SOCK_STREAM,"0.0.0.0",&ports[Any]);
    // The same port again for the other kind of address, and at one address: said once.
    int again = ports[Any];
    waitsOn(AF_INET6,SOCK_STREAM,"::",&again);
    waitsOn(AF_INET,SOCK_DGRAM,"0.0.0.0",&ports[Datagram]);
    waitsOn(AF_INET,SOCK_STREAM,"10.9.8.7",&ports[One]);
    waitsOn(AF_INET6,SOCK_STREAM,"fd00::7",&ports[Six]);
    // A socket that talks to someone waits on nothing.
    int talks = socket(AF_INET,SOCK_STREAM,0);
    struct sockaddr_in to = {.sin_family = AF_INET,.sin_port = htons(ports[Local]),.sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    assert(!connect(talks,(struct sockaddr *)&to,sizeof(to)));
    int sends = socket(AF_INET,SOCK_DGRAM,0);
    to.sin_port = htons(ports[Datagram]);
    assert(!connect(sends,(struct sockaddr *)&to,sizeof(to)));

    int held = deleted("/var/tmp",3*1024*1024);
    assert(dup(held) >= 0);                     // held twice, one file
    deleted("/var/tmp",4096);                   // too small to speak of alone
    deleted("/dev/shm",2*1024*1024);            // in memory
    assert(open("/etc/hostname",O_RDONLY) >= 0);    // not deleted
    if (closed) prctl(PR_SET_DUMPABLE,0);
    assert(write(tell,ports,sizeof(ports)) == sizeof(ports));
    char byte;
    while (read(stay,&byte,1) > 0);
    _exit(0);
}

// Starts a made-up shell that starts the job, and returns the job's process.
static pid_t start(BOOL closed, int ports[Ports], int *stay) {
    int tell[2], hold[2];
    assert(!pipe(tell) && !pipe(hold));
    if (!fork()) {
        prctl(PR_SET_NAME,"made-up-shell");
        pid_t made = fork();
        if (!made) { close(hold[1]); close(tell[0]); job(tell[1],hold[0],closed); }
        close(tell[1]); close(hold[1]);
        assert(write(tell[1] = open("/dev/null",O_WRONLY),"",0) == 0);
        waitpid(made,NULL,0);
        _exit(0);
    }
    close(tell[1]); close(hold[0]);
    assert(read(tell[0],ports,sizeof(int)*Ports) == (ssize_t)(sizeof(int)*Ports));
    *stay = hold[1];
    for (int i = 0; i < 100; i++) {
        FILE *list = popen("pgrep -x made-up-job","r");
        int last = 0, each;
        while (fscanf(list,"%d",&each) == 1) last = each;
        pclose(list);
        if (last) return last;
        usleep(20000);
    }
    abort();
}

// Gives the network of the test's own, which starts with nothing, its loopback and two made-up addresses.
static void makeNetwork(void) {
    int four = socket(AF_INET,SOCK_DGRAM,0), six = socket(AF_INET6,SOCK_DGRAM,0);
    struct ifreq ask = {.ifr_name = "lo"};
    assert(!ioctl(four,SIOCGIFFLAGS,&ask));
    ask.ifr_flags |= IFF_UP;
    if (ioctl(four,SIOCSIFFLAGS,&ask)) { perror("This test needs a network of its own: activity/facts-test"); exit(2); }
    struct ifreq more = {.ifr_name = "lo:1"};
    struct sockaddr_in *at = (struct sockaddr_in *)&more.ifr_addr;
    at->sin_family = AF_INET;
    inet_pton(AF_INET,"10.9.8.7",&at->sin_addr);
    assert(!ioctl(four,SIOCSIFADDR,&more));
    struct { struct in6_addr address; uint32_t length; int index; } sixth = {.length = 128};
    inet_pton(AF_INET6,"fd00::7",&sixth.address);
    sixth.index = (int)if_nametoindex("lo");
    assert(!ioctl(six,SIOCSIFADDR,&sixth));
    close(four); close(six);
    // That took an administrator's rights in this network. The rest runs without any, as the monitor does.
    struct __user_cap_header_struct header = {.version = _LINUX_CAPABILITY_VERSION_3};
    struct __user_cap_data_struct none[2] = {{0}};
    assert(!syscall(SYS_capset,&header,none));
    // An address of the newer kind is not ready at once.
    for (int i = 0; i < 100; i++) {
        int probe = socket(AF_INET6,SOCK_STREAM,0);
        struct sockaddr_in6 to = {.sin6_family = AF_INET6};
        inet_pton(AF_INET6,"fd00::7",&to.sin6_addr);
        int bound = bind(probe,(struct sockaddr *)&to,sizeof(to));
        close(probe);
        if (!bound) return;
        usleep(50000);
    }
    abort();
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    makeNetwork();
    int ports[Ports], stay;
    pid_t made = start(NO,ports,&stay);
    LAProcessEntry *row = find(made);
    LADetailFacts *facts = LAFactsOf(reading,row);

    // What started it, nearest first, as far as the first process.
    assert([[facts ancestors] count] >= 2);
    assert([[[facts ancestors] objectAtIndex:0] isEqual:@"made-up-shell"]);
    assert([[[facts ancestors] objectAtIndex:1] hasPrefix:@"facts-test"]);
    assert(![facts service]);

    NSMutableArray *said = [NSMutableArray array];
    for (LAPort *port in [facts ports])
        [said addObject:[NSString stringWithFormat:@"%s %d %d %@",[port datagram] ? "udp" : "tcp",[port number],
            (int)[port reach],[port address] ?: @"-"]];
    NSArray *wanted = [[NSArray arrayWithObjects:
        [NSString stringWithFormat:@"tcp %d %d -",ports[Local],LAReachHere],
        [NSString stringWithFormat:@"tcp %d %d -",ports[Any],LAReachAny],
        [NSString stringWithFormat:@"udp %d %d -",ports[Datagram],LAReachAny],
        [NSString stringWithFormat:@"tcp %d %d 10.9.8.7",ports[One],LAReachOne],
        [NSString stringWithFormat:@"tcp %d %d fd00::7",ports[Six],LAReachOne],nil]
        sortedArrayUsingSelector:@selector(compare:)];
    if (![[said sortedArrayUsingSelector:@selector(compare:)] isEqual:wanted]) {
        printf("ports: %s\nwanted: %s\n",[[said description] UTF8String],[[wanted description] UTF8String]);
        return 1;
    }
    for (NSUInteger i = 1; i < [[facts ports] count]; i++)
        assert([[[facts ports] objectAtIndex:i-1] number] <= [[[facts ports] objectAtIndex:i] number]);

    // The large file once and the small one. Nothing of what is in memory or still has its name.
    assert([facts heldFiles] == 2);
    assert([facts heldBytes] >= 3*1024*1024+4096 && [facts heldBytes] < 4*1024*1024);

    NSArray *fields = LADetailFields(row,nil,facts), *plain = LAProcessFields(row,nil);
    assert([fields count] == [plain count]+6);
    assert([[field(fields,@"Started by") componentsSeparatedByString:@" › "] containsObject:@"made-up-shell"]);
    assert([field(fields,@"Started by") hasSuffix:@"made-up-shell"]);
    NSString *listening = field(fields,@"Listening on");
    assert([listening rangeOfString:[NSString stringWithFormat:@"TCP %d from this computer only",ports[Local]]].length);
    assert([listening rangeOfString:[NSString stringWithFormat:@"TCP %d from any network",ports[Any]]].length);
    assert([listening rangeOfString:[NSString stringWithFormat:@"UDP %d from any network",ports[Datagram]]].length);
    assert([listening rangeOfString:[NSString stringWithFormat:@"TCP %d at 10.9.8.7",ports[One]]].length);
    assert([[listening componentsSeparatedByString:@", "] count] == 5);
    assert([field(fields,@"Deleted files held") hasSuffix:@" in 2 files, freed when it quits"]);
    // What started it follows its parent, the rest stands before where the program is, and nothing that was
    // there has moved or changed.
    assert([[fields objectAtIndex:[fields indexOfObject:@"Parent PID"]+2] isEqual:@"Started by"]);
    assert([[fields objectAtIndex:[fields indexOfObject:@"Deleted files held"]+2] isEqual:@"Executable"]);
    NSMutableArray *without = [NSMutableArray arrayWithArray:fields];
    for (NSString *key in [NSArray arrayWithObjects:@"Started by",@"Listening on",@"Deleted files held",nil])
        [without removeObjectsInRange:NSMakeRange([without indexOfObject:key],2)];
    assert([without isEqual:plain]);
    assert([LADetailFields(row,nil,nil) isEqual:plain] && !LADetailFields(nil,nil,facts));
    printf("%s\n%s\n%s\n",[field(fields,@"Started by") UTF8String],[listening UTF8String],
        [field(fields,@"Deleted files held") UTF8String]);

    // When it lets go, nothing is held and nothing waits: the facts are of now.
    close(stay);
    for (int i = 0; i < 200 && !kill(made,0); i++) usleep(10000);
    facts = LAFactsOf(reading,row);
    assert(![[facts ports] count] && ![facts heldFiles] && ![facts heldBytes]);
    assert([field(LADetailFields(row,nil,facts),@"Listening on") length] == 0);
    assert(!field(LADetailFields(row,nil,facts),@"Deleted files held"));

    // One that cannot be looked into, as a process of another account cannot, still says what started it.
    made = start(YES,ports,&stay);
    row = find(made);
    facts = LAFactsOf(reading,row);
    char closed[64], link[64];
    snprintf(closed,sizeof(closed),"/proc/%d/fd/0",made);
    assert(readlink(closed,link,sizeof(link)) < 0);
    assert(![[facts ports] count] && ![facts heldFiles]);
    assert([[[facts ancestors] objectAtIndex:0] isEqual:@"made-up-shell"]);
    fields = LADetailFields(row,nil,facts);
    assert(field(fields,@"Started by") && !field(fields,@"Listening on") && !field(fields,@"Deleted files held"));
    close(stay);

    // What the first process started was started by the system.
    assert([[field(LADetailFields(find(1),nil,LAFactsOf(reading,find(1))),@"Started by") description] isEqual:@"The system"]);
    assert(!LAFactsOf(reading,nil));
    while (wait(NULL) > 0);
    puts("Verified what started a process, the ports it waits on at every kind of address, the deleted files "
         "it holds, one that lets go and one that cannot be looked into");
    [pool drain];
    return 0;
}
