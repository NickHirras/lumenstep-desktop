/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Minimal, non-blocking Unix datagram trigger for LumenStep media & hardware keys. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static int valid_action(const char *s, size_t len) {
    if (len == 0 || len >= 64) {
        return 0;
    }
    for (size_t i = 0; i < len; i++) {
        char c = s[i];
        int ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-';
        if (!ok) {
            return 0;
        }
    }
    return 1;
}

int main(int argc, char **argv) {
    if (argc != 2) {
        return 2;
    }
    const char *action = argv[1];
    size_t action_len = strlen(action);
    if (!valid_action(action, action_len)) {
        return 2;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;

    const char *explicit_sock = getenv("LUMEN_MEDIA_KEYS_SOCK");
    int written;
    if (explicit_sock && explicit_sock[0] != '\0') {
        written = snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", explicit_sock);
    } else {
        const char *runtime = getenv("LUMEN_RUN");
        if (!runtime || runtime[0] == '\0') {
            runtime = getenv("XDG_RUNTIME_DIR");
        }
        if (!runtime || runtime[0] == '\0') {
            return 1;
        }
        written = snprintf(addr.sun_path, sizeof(addr.sun_path), "%s/media-keys.sock", runtime);
    }
    if (written <= 0 || (size_t)written >= sizeof(addr.sun_path)) {
        return 1;
    }

    int fd = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (fd < 0) {
        return 1;
    }

    ssize_t sent = sendto(fd, action, action_len, MSG_DONTWAIT,
                          (struct sockaddr *)&addr, sizeof(addr));
    int saved = errno;
    close(fd);
    if (sent != (ssize_t)action_len) {
        (void)saved;
        return 1;
    }
    return 0;
}
