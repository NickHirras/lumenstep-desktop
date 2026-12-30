// SPDX-License-Identifier: LGPL-2.1-or-later
// Which Podman container a terminal is in, and which terminal a container is shown in.
//
// A container has terminals of its own, numbered from 0 again, so nothing a process in it says about its
// terminal names a tab outside. What joins the two is Podman itself: the `podman run`, `exec` or `attach` that
// someone typed stays in their terminal and holds a socket to the container's helper (conmon), which holds the
// container's side. The kernel says which socket is at the other end of one, and a helper's command line names
// its container. Plain C with nothing kept between calls, for Terminal and Activity Monitor alike. It reads
// only processes of this account, and only what they are, never what they say.
#ifndef LUMEN_CONTAINER_LINK_H
#define LUMEN_CONTAINER_LINK_H

#include <ctype.h>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <linux/netlink.h>
#include <linux/rtnetlink.h>
#include <linux/sock_diag.h>
#include <linux/unix_diag.h>

// Each program uses the part it needs.
#define LMContainerPart __attribute__((unused)) static

enum { LMContainerSockets = 32 };

// What `podman exec -it CONTAINER sh -c` is given for a shell in there: bash where the image has it.
#define LMContainerShellScript "command -v bash >/dev/null 2>&1 && exec bash || exec sh"

typedef struct {
    pid_t helper;           // The helper's process.
    char container[65];     // Podman's id: 64 hexadecimal digits.
    char name[128];         // The name people know it by, or "" when the helper gives none.
    int joined;             // Whether the helper serves a command joined to a running container (`exec`).
} LMContainerHelper;

// The numbers of the sockets a process holds. Returns how many, at most LMContainerSockets.
LMContainerPart int LMContainerSocketsOf(pid_t pid, unsigned long sockets[LMContainerSockets]) {
    char path[64], link[64];
    snprintf(path,sizeof(path),"/proc/%d/fd",(int)pid);
    DIR *folder = opendir(path);
    if (!folder) return 0;
    int count = 0;
    struct dirent *entry;
    while (count < LMContainerSockets && (entry = readdir(folder))) {
        if (!isdigit((unsigned char)entry->d_name[0])) continue;
        ssize_t length = readlinkat(dirfd(folder),entry->d_name,link,sizeof(link)-1);
        if (length <= 0) continue;
        link[length] = 0;
        unsigned long number;
        if (sscanf(link,"socket:[%lu]",&number) == 1) sockets[count++] = number;
    }
    closedir(folder);
    return count;
}

// The socket at the other end of a connected Unix socket, or 0. `netlink` is a NETLINK_SOCK_DIAG socket.
LMContainerPart unsigned long LMContainerPeer(int netlink, unsigned long socket) {
    struct { struct nlmsghdr header; struct unix_diag_req ask; } request;
    memset(&request,0,sizeof(request));
    request.header.nlmsg_len = sizeof(request);
    request.header.nlmsg_type = SOCK_DIAG_BY_FAMILY;
    request.header.nlmsg_flags = NLM_F_REQUEST;
    request.ask.sdiag_family = AF_UNIX;
    request.ask.udiag_ino = (unsigned)socket;
    request.ask.udiag_show = UDIAG_SHOW_PEER;
    request.ask.udiag_cookie[0] = request.ask.udiag_cookie[1] = (unsigned)-1;
    if (send(netlink,&request,sizeof(request),0) != (ssize_t)sizeof(request)) return 0;
    char answer[1024];
    ssize_t length = recv(netlink,answer,sizeof(answer),0);
    if (length < (ssize_t)sizeof(struct nlmsghdr)) return 0;
    struct nlmsghdr *header = (struct nlmsghdr *)answer;
    // A socket of another kind, or one that has gone, is answered with an error.
    if (!NLMSG_OK(header,(size_t)length) || header->nlmsg_type != SOCK_DIAG_BY_FAMILY) return 0;
    struct unix_diag_msg *message = NLMSG_DATA(header);
    int left = (int)(header->nlmsg_len - NLMSG_LENGTH(sizeof(*message)));
    for (struct rtattr *part = (struct rtattr *)(message+1); RTA_OK(part,left); part = RTA_NEXT(part,left))
        if (part->rta_type == UNIX_DIAG_PEER && RTA_PAYLOAD(part) >= sizeof(unsigned))
            return *(unsigned *)RTA_DATA(part);
    return 0;
}

// The other ends of every socket a process holds. Returns how many.
LMContainerPart int LMContainerPeersOf(pid_t pid, unsigned long peers[LMContainerSockets]) {
    unsigned long sockets[LMContainerSockets];
    int held = LMContainerSocketsOf(pid,sockets), count = 0;
    if (!held) return 0;
    int netlink = socket(AF_NETLINK,SOCK_DGRAM|SOCK_CLOEXEC,NETLINK_SOCK_DIAG);
    if (netlink < 0) return 0;
    // A kernel that does not answer must not hold up a window.
    struct timeval wait = {0,200000};
    setsockopt(netlink,SOL_SOCKET,SO_RCVTIMEO,&wait,sizeof(wait));
    for (int i = 0; i < held; i++) {
        unsigned long peer = LMContainerPeer(netlink,sockets[i]);
        if (peer) peers[count++] = peer;
    }
    close(netlink);
    return count;
}

// Whether a process of this account runs the program `name`, as the kernel calls it.
LMContainerPart int LMContainerIsProgram(pid_t pid, const char *name) {
    char path[64], text[32] = "";
    struct stat about;
    snprintf(path,sizeof(path),"/proc/%d",(int)pid);
    if (stat(path,&about) || about.st_uid != getuid()) return 0;
    snprintf(path,sizeof(path),"/proc/%d/comm",(int)pid);
    FILE *file = fopen(path,"r");
    if (!file) return 0;
    if (!fgets(text,sizeof(text),file)) text[0] = 0;
    fclose(file);
    text[strcspn(text,"\n")] = 0;
    return !strcmp(text,name);
}

// What a helper's command line says of it. Returns 0 for a process that is not a helper of this account.
LMContainerPart int LMContainerReadHelper(pid_t pid, LMContainerHelper *helper) {
    if (!LMContainerIsProgram(pid,"conmon")) return 0;
    char path[64], text[8192];
    snprintf(path,sizeof(path),"/proc/%d/cmdline",(int)pid);
    FILE *file = fopen(path,"r");
    if (!file) return 0;
    size_t length = fread(text,1,sizeof(text)-1,file);
    fclose(file);
    text[length] = 0;
    memset(helper,0,sizeof(*helper));
    helper->helper = pid;
    for (char *word = text; word < text+length; word += strlen(word)+1) {
        char *next = word+strlen(word)+1;
        if (!strcmp(word,"--exec-attach") || !strcmp(word,"--exec-process-spec")) helper->joined = 1;
        if (next >= text+length) break;
        if (!strcmp(word,"-c") && strlen(next) == 64 && strspn(next,"0123456789abcdef") == 64)
            memcpy(helper->container,next,64);
        else if (!strcmp(word,"-n")) snprintf(helper->name,sizeof(helper->name),"%s",next);
    }
    return helper->container[0] != 0;
}

// Calls `each` for every process of the system by number, until it returns non-zero, and returns that.
LMContainerPart long LMContainerEachProcess(long (*each)(pid_t pid, void *context), void *context) {
    DIR *folder = opendir("/proc");
    if (!folder) return 0;
    long found = 0;
    struct dirent *entry;
    while (!found && (entry = readdir(folder)))
        if (isdigit((unsigned char)entry->d_name[0])) found = each((pid_t)atol(entry->d_name),context);
    closedir(folder);
    return found;
}

LMContainerPart int LMContainerShares(pid_t pid, const unsigned long *wanted, int count) {
    unsigned long sockets[LMContainerSockets];
    int held = LMContainerSocketsOf(pid,sockets);
    for (int i = 0; i < held; i++)
        for (int j = 0; j < count; j++) if (sockets[i] == wanted[j]) return 1;
    return 0;
}

struct LMContainerSearch {
    const unsigned long *peers; int count;      // The sockets looked for.
    const char *container; long terminal;       // Or the container and its terminal's number.
    LMContainerHelper found, first;
};

LMContainerPart long LMContainerHelperWithPeer(pid_t pid, void *context) {
    struct LMContainerSearch *search = context;
    LMContainerHelper helper;
    if (!LMContainerReadHelper(pid,&helper) || !LMContainerShares(pid,search->peers,search->count)) return 0;
    search->found = helper;
    return 1;
}

// The container that a program in a terminal is joined to: `client` is the `podman` that someone runs there.
// Returns 1 and fills `found`, or 0 for a program that is joined to none.
LMContainerPart int LMContainerOfClient(pid_t client, LMContainerHelper *found) {
    unsigned long peers[LMContainerSockets];
    struct LMContainerSearch search = {0};
    if (!LMContainerIsProgram(client,"podman")) return 0;
    search.peers = peers;
    if (!(search.count = LMContainerPeersOf(client,peers))) return 0;
    if (!LMContainerEachProcess(LMContainerHelperWithPeer,&search)) return 0;
    *found = search.found;
    return 1;
}

// Whether the helper holds the container's terminal of that number.
LMContainerPart int LMContainerHoldsTerminal(pid_t pid, long terminal) {
    char path[320], link[64], line[128];
    snprintf(path,sizeof(path),"/proc/%d/fd",(int)pid);
    DIR *folder = opendir(path);
    if (!folder) return 0;
    int holds = 0;
    struct dirent *entry;
    while (!holds && (entry = readdir(folder))) {
        ssize_t length = readlinkat(dirfd(folder),entry->d_name,link,sizeof(link)-1);
        if (length < 4) continue;
        link[length] = 0;
        if (strcmp(link+length-4,"ptmx")) continue;
        snprintf(path,sizeof(path),"/proc/%d/fdinfo/%s",(int)pid,entry->d_name);
        FILE *file = fopen(path,"r");
        if (!file) continue;
        long number;
        while (fgets(line,sizeof(line),file))
            if (sscanf(line,"tty-index: %ld",&number) == 1 && number == terminal) holds = 1;
        fclose(file);
    }
    closedir(folder);
    return holds;
}

LMContainerPart long LMContainerHelperOf(pid_t pid, void *context) {
    struct LMContainerSearch *search = context;
    LMContainerHelper helper;
    if (!LMContainerReadHelper(pid,&helper) || strcmp(helper.container,search->container)) return 0;
    if (search->terminal >= 0 && LMContainerHoldsTerminal(pid,search->terminal)) { search->found = helper; return 1; }
    // The helper the container started with shows what the container itself runs.
    if (!helper.joined) search->first = helper;
    return 0;
}

LMContainerPart long LMContainerClientWithPeer(pid_t pid, void *context) {
    struct LMContainerSearch *search = context;
    return LMContainerIsProgram(pid,"podman") && LMContainerShares(pid,search->peers,search->count) ? pid : 0;
}

// The program in a terminal outside that shows the container's terminal `terminal` (its number in there), or
// with -1, or when nobody shows that one, the container's own. Returns its process or 0: a container started
// in the background is shown nowhere.
LMContainerPart pid_t LMContainerClient(const char *container, long terminal) {
    unsigned long peers[LMContainerSockets];
    struct LMContainerSearch search = {0};
    search.container = container; search.terminal = terminal;
    for (int pass = 0; pass < 2; pass++) {
        LMContainerHelper helper;
        if (!pass) {
            if (terminal < 0 || !LMContainerEachProcess(LMContainerHelperOf,&search)) continue;
            helper = search.found;
        } else {
            // Every helper is read, since the first is told from the others only by what it serves.
            search.terminal = -1;
            LMContainerEachProcess(LMContainerHelperOf,&search);
            helper = search.first;
        }
        if (!helper.helper) return 0;
        search.peers = peers;
        if (!(search.count = LMContainerPeersOf(helper.helper,peers))) continue;
        pid_t client = (pid_t)LMContainerEachProcess(LMContainerClientWithPeer,&search);
        if (client) return client;
    }
    return 0;
}

#endif
