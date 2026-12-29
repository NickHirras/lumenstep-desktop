// SPDX-License-Identifier: GPL-2.0-or-later
// A made-up population of processes for activity/bench, in the test's own
// container. Most rest. One in twenty is an "app" with threads, open files
// and a long command line, one wakes fifty times a second and one writes.
//
//   bench-procs COUNT [CHURN]    CHURN processes end and start each second
//
// It prints "ready" once every process runs, and ends them all when it ends.
#define _GNU_SOURCE
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static void *rest(void *unused) {
    (void)unused;
    for (;;) pause();
    return NULL;
}

static void nap(long ms) {
    struct timespec t = { ms/1000, (ms%1000)*1000000L };
    nanosleep(&t,NULL);
}

static int role(const char *name, const char *kind) {
    prctl(PR_SET_PDEATHSIG,SIGKILL);
    prctl(PR_SET_NAME,name);
    if (getppid() == 1) return 0;
    if (!strcmp(kind,"app")) {
        for (int i=0; i<150; i++) if (open("/dev/null",O_RDONLY|O_CLOEXEC) < 0) break;
        for (int i=0; i<7; i++) { pthread_t t; pthread_create(&t,NULL,rest,NULL); }
        for (;;) pause();
    }
    if (!strcmp(kind,"waker")) {
        volatile unsigned long sum = 0;
        for (;;) { for (int i=0; i<20000; i++) sum += i; nap(20); }
    }
    if (!strcmp(kind,"writer")) {
        char path[64], block[4096];
        memset(block,'x',sizeof(block));
        snprintf(path,sizeof(path),"/tmp/bench-io-%d",getpid());
        int fd = open(path,O_WRONLY|O_CREAT|O_TRUNC|O_CLOEXEC,0600);
        unlink(path);
        for (;;) { if (pwrite(fd,block,sizeof(block),0) < 0) break; nap(100); }
    }
    for (;;) pause();
}

static pid_t start(const char *self, int number) {
    const char *kind = number%20==0 ? "app" : number%20==1 ? "waker" : number%20==2 ? "writer" : "idle";
    pid_t pid = fork();
    if (pid) return pid;
    char name[32];
    snprintf(name,sizeof(name),"%s-%d",kind,number);
    // An app's command line is long, as a browser's is.
    char pad[600];
    memset(pad,'a',sizeof(pad)-1);
    pad[sizeof(pad)-1] = 0;
    if (!strcmp(kind,"app"))
        execl(self,name,"--role",kind,"--type=renderer","--enable-features=Made,Up",pad,(char *)NULL);
    else execl(self,name,"--role",kind,(char *)NULL);
    _exit(127);
}

int main(int argc, char **argv) {
    if (argc >= 3 && !strcmp(argv[1],"--role")) return role(argv[0],argv[2]);
    int count = argc > 1 ? atoi(argv[1]) : 300, churn = argc > 2 ? atoi(argv[2]) : 0;
    if (count < 1 || count > 20000) return 2;
    prctl(PR_SET_PDEATHSIG,SIGTERM);
    pid_t *pids = calloc((size_t)count,sizeof(pid_t));
    for (int i=0; i<count; i++) pids[i] = start("/proc/self/exe",i);
    nap(300 + count/10);
    puts("ready");
    fflush(stdout);
    if (!churn) for (;;) pause();
    // The ones that rest come and go. The rest keep their numbers, as apps do.
    unsigned seed = 1;
    int born = count;
    for (;;) {
        int slot = (int)(rand_r(&seed) % (unsigned)count);
        if (slot%20 < 3) continue;
        kill(pids[slot],SIGKILL);
        waitpid(pids[slot],NULL,0);
        pids[slot] = start("/proc/self/exe",born++ * 20 + 5);
        nap(1000/churn);
    }
}
