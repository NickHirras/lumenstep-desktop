// SPDX-License-Identifier: GPL-2.0-or-later
// open-drive DEVICE NUMBER r|rw FLAGS
//
// Opens a drive and hands it to Files over standard output, a socket. Files
// runs it through as-root for an account that needs no password to be root.
// Everyone else gets the drive from UDisks, which asks for one. NUMBER is the
// device the person chose: the path can name another one by now.
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 5) return 2;
    int flags = atoi(argv[4]) & O_EXCL;
    int fd = open(argv[1], (strcmp(argv[3], "rw") ? O_RDONLY : O_RDWR) | flags | O_CLOEXEC | O_NOFOLLOW);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || st.st_rdev != strtoull(argv[2], NULL, 10)) return 1;
    char byte = 0, control[CMSG_SPACE(sizeof fd)] = {0};
    struct iovec part = {&byte, 1};
    struct msghdr message = {.msg_iov = &part, .msg_iovlen = 1, .msg_control = control, .msg_controllen = sizeof control};
    struct cmsghdr *head = CMSG_FIRSTHDR(&message);
    head->cmsg_level = SOL_SOCKET;
    head->cmsg_type = SCM_RIGHTS;
    head->cmsg_len = CMSG_LEN(sizeof fd);
    memcpy(CMSG_DATA(head), &fd, sizeof fd);
    return sendmsg(STDOUT_FILENO, &message, MSG_NOSIGNAL) == 1 ? 0 : 1;
}
