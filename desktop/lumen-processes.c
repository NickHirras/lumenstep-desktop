// SPDX-License-Identifier: GPL-2.0-or-later
// Find processes by name in one step. The shell looks through all of them whenever one starts, for a screen
// recorder, and Python takes the interpreter's lock again for each file it reads.
#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

// A list is its words one after another, each with its end, then an empty one.
static bool listed(const char *list, const char *name, bool prefix) {
    for (const char *word = list; *word; word += strlen(word) + 1)
        if (prefix ? !strncmp(word, name, strlen(word)) : !strcasecmp(word, name))
            return true;
    return false;
}

static ssize_t text(int all, const char *pid, const char *name, char *into, size_t size) {
    char path[32];
    snprintf(path, sizeof path, "%.15s/%s", pid, name);
    int file = openat(all, path, O_RDONLY | O_CLOEXEC);
    if (file < 0)
        return -1;
    ssize_t got = read(file, into, size - 1);
    close(file);
    into[got < 0 ? 0 : got] = 0;
    return got;
}

static const char *base(const char *path) {
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

// The program a process runs, or how it was started where the system does not say.
static bool runs(int all, const char *pid, const char *programs) {
    char link[32], path[PATH_MAX + 1];
    snprintf(link, sizeof link, "%.15s/exe", pid);
    ssize_t length = readlinkat(all, link, path, sizeof path - 1);
    if (length > 0) {
        path[length] = 0;
    } else if (text(all, pid, "cmdline", path, sizeof path) <= 0) {
        return false;
    }
    return listed(programs, base(path), false);
}

static bool titled(int all, const char *pid, const char *titles) {
    char title[64];
    if (text(all, pid, "comm", title, sizeof title) <= 0)
        return false;
    title[strcspn(title, "\n")] = 0;
    return listed(titles, title, true);
}

// Put in `found` the processes under `root` that run one of `programs`, or, when `owner` is not -1, that
// account's processes with a title that starts like one of `titles`. Returns how many there are, which can be
// more than fit, or -1.
int lumen_processes(const char *root, const char *programs, const char *titles, int owner, int *found, int room) {
    DIR *all = opendir(root);
    if (!all)
        return -1;
    int count = 0;
    for (struct dirent *entry; (entry = readdir(all));) {
        char *end;
        long pid = strtol(entry->d_name, &end, 10);
        if (!isdigit((unsigned char)entry->d_name[0]) || *end)
            continue;
        const char *name = entry->d_name;
        struct stat info;
        bool match = programs ? runs(dirfd(all), name, programs)
                              : (owner < 0 || (!fstatat(dirfd(all), name, &info, 0) && info.st_uid == (uid_t)owner))
                                    && titled(dirfd(all), name, titles);
        if (match && count++ < room)
            found[count - 1] = (int)pid;
    }
    closedir(all);
    return count;
}
