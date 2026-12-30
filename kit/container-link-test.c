// SPDX-License-Identifier: LGPL-2.1-or-later
// kit/LumenContainerLink.h against the stand-ins of container-link-stand-in.c. kit/test builds them as
// `conmon` and `podman` in the folder named first.
#define _GNU_SOURCE
#include "LumenContainerLink.h"
#include <assert.h>
#include <signal.h>
#include <sys/wait.h>

static const char *folder;
static int feeds[16], fed;

// Starts a stand-in that lives while this test holds the other end of its standard input.
static pid_t start(const char *program, const char *socket, char *const words[]) {
    int feed[2];
    assert(!pipe(feed));
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        char path[512];
        dup2(feed[0],0); close(feed[0]); close(feed[1]);
        for (int i = 0; i < fed; i++) close(feeds[i]);
        setenv("LUMEN_STAND_IN_SOCKET",socket,1);
        snprintf(path,sizeof(path),"%s/%s",folder,program);
        execv(path,words);
        _exit(127);
    }
    close(feed[0]);
    feeds[fed++] = feed[1];
    return child;
}
static void waitFor(const char *path) { for (int i = 0; i < 200 && access(path,F_OK); i++) usleep(10000); assert(!access(path,F_OK)); }
// A client has joined once the helper's end exists.
static void joined(pid_t client) {
    unsigned long peers[LMContainerSockets];
    for (int i = 0; i < 200 && !LMContainerPeersOf(client,peers); i++) usleep(10000);
    assert(LMContainerPeersOf(client,peers));
}

int main(int count, char **words) {
    assert(count == 2);
    folder = words[1];
    char one[512], two[512], other[512], id[65], another[65];
    memset(id,'a',64); id[64] = 0; memset(another,'b',64); another[64] = 0;
    snprintf(one,sizeof(one),"%s/one",folder); snprintf(two,sizeof(two),"%s/two",folder);
    snprintf(other,sizeof(other),"%s/other",folder);

    // A container with its own helper, a command joined to it, and a second container nobody shows.
    pid_t first = start("conmon",one,(char *[]){"conmon","-c",id,"-u",id,"-n","made-up box","--socket",one,NULL});
    waitFor(one);
    pid_t runs = start("podman",one,(char *[]){"podman","run","-it","image",NULL});
    joined(runs);
    pid_t second = start("conmon",two,(char *[]){"conmon","-c",id,"-n","made-up box","--exec-attach","--socket",two,NULL});
    waitFor(two);
    pid_t enters = start("podman",two,(char *[]){"podman","exec","-it","made-up box","sh",NULL});
    joined(enters);
    start("conmon",other,(char *[]){"conmon","-c",another,"-n","background","--socket",other,NULL});
    waitFor(other);

    LMContainerHelper found;
    assert(LMContainerOfClient(runs,&found));
    assert(found.helper == first && !strcmp(found.container,id) && !strcmp(found.name,"made-up box") && !found.joined);
    assert(LMContainerOfClient(enters,&found));
    assert(found.helper == second && !strcmp(found.container,id) && found.joined);
    // A helper is no client, nor is this test, nor a process that is gone or none.
    assert(!LMContainerOfClient(first,&found) && !LMContainerOfClient(getpid(),&found));
    assert(!LMContainerOfClient(0,&found) && !LMContainerOfClient(-1,&found) && !LMContainerOfClient(0x3ffffff,&found));

    // Each stand-in helper holds whichever terminal it was given, so their numbers are looked for.
    long firsts = -1, seconds = -1;
    for (long i = 0; i < 4096 && (firsts < 0 || seconds < 0); i++) {
        if (firsts < 0 && LMContainerHoldsTerminal(first,i)) firsts = i;
        if (seconds < 0 && LMContainerHoldsTerminal(second,i)) seconds = i;
    }
    assert(firsts >= 0 && seconds >= 0 && firsts != seconds);
    assert(LMContainerClient(id,firsts) == runs);
    assert(LMContainerClient(id,seconds) == enters);
    // A process with no terminal in there, or with one that nobody shows, is where the container is.
    assert(LMContainerClient(id,-1) == runs);
    assert(LMContainerClient(id,4000) == runs);
    // One in the background is shown nowhere, and neither is one that does not exist.
    assert(!LMContainerClient(another,-1) && !LMContainerClient(another,0));
    char none[65]; memset(none,'c',64); none[64] = 0;
    assert(!LMContainerClient(none,-1) && !LMContainerClient("",0) && !LMContainerClient("../x",0));

    // When the program in the terminal ends, nothing shows its command any more, and the container's own
    // terminal is the answer.
    kill(enters,SIGKILL); waitpid(enters,NULL,0);
    assert(LMContainerClient(id,seconds) == runs);
    kill(runs,SIGKILL); waitpid(runs,NULL,0);
    assert(!LMContainerClient(id,firsts) && !LMContainerClient(id,-1));

    for (int i = 0; i < fed; i++) close(feeds[i]);
    while (wait(NULL) > 0);
    puts("container link: a program in a terminal to its container, a container's terminals to their programs, and none");
    return 0;
}
