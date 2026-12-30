// SPDX-License-Identifier: GPL-2.0-or-later
// Holds Whereabouts to real terminals of its own making, and to made-up processes for what a container
// cannot give: high terminal numbers, a console and Podman's control groups. Run it through where-test,
// in a disposable container.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#import "Whereabouts.h"
#include <assert.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#define ID @"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

static void same(NSString *got, NSString *wanted, const char *what) {
    if (got == wanted || [got isEqualToString:wanted]) return;
    fprintf(stderr,"%s: got %s, wanted %s\n",what,[got UTF8String] ?: "nil",[wanted UTF8String] ?: "nil");
    exit(1);
}

// A child on the terminal `slave` that reports its own pid and its grandchild's, then waits. The grandchild
// is the reading end of a pipeline, so its standard input is not the terminal and only its record says it.
static void onTerminal(const char *slave) {
    int report[2], feed[2];
    assert(pipe(report) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        assert(setsid() > 0);
        int fd = open(slave,O_RDWR);
        assert(fd >= 0 && ioctl(fd,TIOCSCTTY,0) == 0);
        dup2(fd,0); dup2(fd,1); dup2(fd,2);
        assert(pipe(feed) == 0);
        pid_t grand = fork();
        assert(grand >= 0);
        if (grand == 0) {
            dup2(feed[0],0); close(feed[0]); close(feed[1]); close(report[1]);
            pause();
            _exit(0);
        }
        pid_t pids[2] = { getpid(), grand };
        assert(write(report[1],pids,sizeof(pids)) == sizeof(pids));
        pause();
        _exit(0);
    }
    close(report[1]);
    pid_t pids[2];
    assert(read(report[0],pids,sizeof(pids)) == sizeof(pids));
    close(report[0]);
    NSString *wanted = [NSString stringWithUTF8String:slave];
    same(LATerminalOf(pids[0]),wanted,"a child on a terminal");
    // On a terminal of this session, the one that shows it is its own.
    same(LATerminalShowing(pids[0]),wanted,"what shows a child on a terminal");
    same(LATerminalShowing(0),nil,"what shows no process");
    same(LATerminalOf(pids[1]),wanted,"a grandchild in a pipeline");
    kill(pids[0],SIGKILL); kill(pids[1],SIGKILL);
    waitpid(child,NULL,0);
}

static void realProcesses(void) {
    int master = posix_openpt(O_RDWR|O_NOCTTY);
    assert(master >= 0 && grantpt(master) == 0 && unlockpt(master) == 0);
    const char *slave = ptsname(master);
    assert(slave);
    char name[64];
    snprintf(name,sizeof(name),"%s",slave);
    // The same name a program on it is told.
    int fd = open(name,O_RDWR|O_NOCTTY);
    assert(fd >= 0 && ttyname(fd) && !strcmp(ttyname(fd),name));
    close(fd);
    onTerminal(name);
    close(master);

    int ready[2];
    assert(pipe(ready) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        assert(setsid() > 0);
        assert(write(ready[1],"",1) == 1);
        pause();
        _exit(0);
    }
    char byte;
    assert(read(ready[0],&byte,1) == 1);
    same(LATerminalOf(child),nil,"a child with no terminal");
    kill(child,SIGKILL);
    // Ended but not yet collected, then gone.
    siginfo_t info;
    assert(waitid(P_PID,child,&info,WEXITED|WNOWAIT) == 0);
    same(LATerminalOf(child),nil,"a zombie");
    waitpid(child,NULL,0);
    same(LATerminalOf(child),nil,"a process that has ended");
    same(LATerminalOf(0),nil,"pid 0");
    same(LATerminalOf(-1),nil,"a negative pid");
    same(LAContainerOf(0),nil,"the container of pid 0");
    same(LAContainerOf(-1),nil,"the container of a negative pid");
    same(LAContainerOf(child),nil,"the container of a process that has ended");
}

static void put(const char *root, int pid, const char *name, NSString *text) {
    char path[4096];
    snprintf(path,sizeof(path),"%s/%d",root,pid);
    mkdir(path,0700);
    snprintf(path,sizeof(path),"%s/%d/%s",root,pid,name);
    FILE *file = fopen(path,"w");
    assert(file && fputs([text UTF8String],file) >= 0 && fclose(file) == 0);
}

// A stat line up to a few fields past the terminal.
static NSString *statLine(NSString *name, unsigned major, unsigned minor) {
    unsigned device = (minor & 0xff) | (major << 8) | ((minor & 0xfff00) << 12);
    return [NSString stringWithFormat:@"100 (%@) S 1 100 100 %d -1 4194560 0 0\n",name,(int)device];
}

static void madeUpTerminals(const char *root) {
    put(root,100,"stat",statLine(@"bash",136,7));
    same(LATerminalOf(100),@"/dev/pts/7","a made-up terminal");
    put(root,101,"stat",statLine(@"a ) S 9 9 9 0 (b) c",136,3));
    same(LATerminalOf(101),@"/dev/pts/3","a name with spaces and parentheses");
    put(root,102,"stat",statLine(@"sh",137,4));
    same(LATerminalOf(102),@"/dev/pts/260","the second major");
    put(root,103,"stat",statLine(@"sh",136,300));
    same(LATerminalOf(103),@"/dev/pts/300","the high bits of the minor");
    put(root,104,"stat",statLine(@"sh",143,0xfffff));
    same(LATerminalOf(104),@"/dev/pts/1050367","the highest bits of the minor");
    put(root,105,"stat",statLine(@"getty",4,1));
    same(LATerminalOf(105),nil,"a console");
    put(root,106,"stat",statLine(@"sh",135,1));
    same(LATerminalOf(106),nil,"the major below the pseudo-terminals");
    put(root,107,"stat",statLine(@"sh",144,1));
    same(LATerminalOf(107),nil,"the major above the pseudo-terminals");
    put(root,108,"stat",@"108 (sh) S 1 108 108 0 -1\n");
    same(LATerminalOf(108),nil,"no terminal");
    put(root,109,"stat",@"109 (sh) S 1 109");
    same(LATerminalOf(109),nil,"a cut file");
    put(root,110,"stat",@"110 (sh) S 1 110 110 348");
    same(LATerminalOf(110),nil,"a cut terminal number");
    put(root,111,"stat",@"111 (sh");
    same(LATerminalOf(111),nil,"a cut name");
    put(root,112,"stat",@"");
    same(LATerminalOf(112),nil,"an empty file");
    same(LATerminalOf(113),nil,"a missing file");
}

static void units(void) {
    same(LAContainerOfUnit([NSString stringWithFormat:@"libpod-%@.scope",ID]),ID,"a libpod scope");
    NSArray *others = [NSArray arrayWithObjects:
        [NSString stringWithFormat:@"libpod-conmon-%@.scope",ID],
        [NSString stringWithFormat:@"libpod-%@.scope",[ID substringToIndex:63]],
        [NSString stringWithFormat:@"libpod-%@0.scope",ID],
        [NSString stringWithFormat:@"libpod-%@.scope",[ID uppercaseString]],
        [NSString stringWithFormat:@"libpod-%@g.scope",[ID substringToIndex:63]],
        [NSString stringWithFormat:@"libpod-%@.service",ID],
        [NSString stringWithFormat:@"docker-%@.scope",ID],
        @"app-foo.scope",@"foo.service",@"",nil];
    for (NSString *unit in others) same(LAContainerOfUnit(unit),nil,[unit UTF8String]);
    same(LAContainerOfUnit(nil),nil,"no unit");
}

static void madeUpContainers(const char *root) {
    NSString *slice = @"/user.slice/user-1000.slice/user@1000.service/user.slice";
    put(root,200,"cgroup",[NSString stringWithFormat:@"0::%@/libpod-%@.scope/container\n",slice,ID]);
    same(LAContainerOf(200),ID,"a process in a container");
    put(root,201,"cgroup",[NSString stringWithFormat:@"0::%@/libpod-conmon-%@.scope\n",slice,ID]);
    same(LAContainerOf(201),nil,"the container's monitor");
    put(root,202,"cgroup",[NSString stringWithFormat:@"0::%@/libpod-%@.scope/container/init.scope\n",slice,ID]);
    same(LAContainerOf(202),ID,"a group further below");
    // An older hierarchy lists more lines, and only the one of the single tree counts.
    put(root,203,"cgroup",[NSString stringWithFormat:@"1:name=systemd:/x\n0::%@/libpod-%@.scope\n",slice,ID]);
    same(LAContainerOf(203),ID,"a line that is not the first");
    put(root,204,"cgroup",@"0::/user.slice/user-1000.slice/session-2.scope\n");
    same(LAContainerOf(204),nil,"a login session");
    put(root,205,"cgroup",@"");
    same(LAContainerOf(205),nil,"an empty control group");
    same(LAContainerOf(206),nil,"a missing control group");
}

static void commands(void) {
    NSArray *command = LAContainerShellCommand(ID);
    NSArray *wanted = [NSArray arrayWithObjects:@"/usr/bin/podman",@"exec",@"-it",ID,@"sh",@"-c",
        @"command -v bash >/dev/null 2>&1 && exec bash || exec sh",nil];
    assert([command isEqualToArray:wanted]);
    NSString *short63 = [ID substringToIndex:63], *short62 = [ID substringToIndex:62];
    NSArray *others = [NSArray arrayWithObjects:
        [short63 stringByAppendingString:@";"],
        [short63 stringByAppendingString:@" "],
        [@"-" stringByAppendingString:short63],
        [short62 stringByAppendingString:@"\n0"],
        [ID stringByAppendingString:@";id"],
        [ID uppercaseString],short63,@"",@"--latest",nil];
    for (NSString *other in others) assert(LAContainerShellCommand(other) == nil);
    assert(LAContainerShellCommand(nil) == nil);
}

int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    alarm(30);
    unsetenv("LUMEN_ACTIVITY_PROCESS_ROOT");
    realProcesses();
    char root[] = "/tmp/where-XXXXXX";
    assert(mkdtemp(root));
    setenv("LUMEN_ACTIVITY_PROCESS_ROOT",root,1);
    madeUpTerminals(root);
    units();
    madeUpContainers(root);
    commands();
    puts("Verified the terminal of real and made-up processes, containers by unit and control group, "
         "and the shell command");
    [pool drain];
    return 0;
}
