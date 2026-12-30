// SPDX-License-Identifier: LGPL-2.1-or-later
// Stand-ins for Podman's two ends, for tests that have no Podman: built once as `conmon` and once as `podman`,
// since the kernel's name for a process is what tells them apart.
//
//   conmon -c ID -n NAME [--exec-attach] --socket PATH     holds a terminal of its own and waits at PATH
//   podman WORDS... (with LUMEN_STAND_IN_SOCKET=PATH)      joins PATH and stays until its terminal goes
//
// Each ends when its standard input does, or after ten minutes.
#define _GNU_SOURCE
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/un.h>

int main(int count, char **words) {
    const char *path = getenv("LUMEN_STAND_IN_SOCKET");
    for (int i = 1; i+1 < count; i++) if (!strcmp(words[i],"--socket")) path = words[i+1];
    if (!path) { fprintf(stderr,"No socket named\n"); return 2; }
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    snprintf(address.sun_path,sizeof(address.sun_path),"%s",path);
    int joined = socket(AF_UNIX,SOCK_STREAM,0), listener = -1;
    if (strstr(words[0],"conmon")) {
        // The container's side of its terminal, as the real helper holds it.
        if (posix_openpt(O_RDWR|O_NOCTTY) < 0) return 3;
        listener = joined;
        unlink(path);
        if (bind(listener,(struct sockaddr *)&address,sizeof(address)) || listen(listener,4)) return 4;
        joined = -1;
    } else if (connect(joined,(struct sockaddr *)&address,sizeof(address))) return 5;
    alarm(600);
    for (;;) {
        struct pollfd waits[2] = {{0,POLLIN,0},{listener,POLLIN,0}};
        if (poll(waits,listener < 0 ? 1 : 2,-1) < 0) return 6;
        if (listener >= 0 && (waits[1].revents & POLLIN)) accept(listener,NULL,NULL);
        if (waits[0].revents & (POLLHUP|POLLERR)) return 0;
        if (waits[0].revents & POLLIN) { char byte; if (read(0,&byte,1) <= 0) return 0; }
    }
}
