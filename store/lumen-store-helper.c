// SPDX-License-Identifier: GPL-2.0-or-later
// Scoped privileged helper for LumenStore APT package and repository changes.
// Three routes reach it, and all three arrive with real and effective UID 0:
// pkexec after polkit authorized the action for the command's class, sudo when
// the system's own sudo rules let the account run it without a password, and
// root itself in a disposable test container. It never uses a shell, never
// allows an unsigned repository and repeats every check on each route.
#define _GNU_SOURCE
#include <ctype.h>
#include "StorePlan.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/pidfd.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

#define KEYRING_DIR "/etc/apt/keyrings"
#define SOURCES_DIR "/etc/apt/sources.list.d"
#define ALLOW_FILE_REPOS_MARKER "/etc/lumen-store/allow-file-repos"
#define FWUPDMGR_PATH "/usr/bin/fwupdmgr"
#define MAX_DEB_BYTES (512LL * 1024LL * 1024LL)
#define MAX_KEY_BYTES (1024LL * 1024LL)
#define MAX_FWUPD_JSON_BYTES (2 * 1024 * 1024)
#define MAX_FWUPD_DEVICES 64
// How long a package change waits for another package manager before it gives
// up, in seconds. A test builds the helper with a shorter wait.
#ifndef STORE_LOCK_WAIT
#define STORE_LOCK_WAIT 600
#endif
// The longest the package system is held still before a run begins, in
// seconds: two simulations, which take a few seconds on a slow computer.
#ifndef STORE_HOLD_LIMIT
#define STORE_HOLD_LIMIT 300
#endif
// A setup step that was asked to stop is given this long, in seconds, before it is ended.
#ifndef STORE_STOP_GRACE
#define STORE_STOP_GRACE 10
#endif
// How long the requester is waited for when it does not take what the run
// says, in seconds. After that the run goes on and is no longer heard.
#ifndef STORE_LISTEN_LIMIT
#define STORE_LISTEN_LIMIT 20
#endif
// Both a repair and a run of reviewed package changes name their packages.
#define REPAIR_NAMES 64
#define PLAN_ARGV (16 + (REPAIR_NAMES > STORE_BATCH_LIMIT ? REPAIR_NAMES : STORE_BATCH_LIMIT))

static char *const SAFE_ENV[] = {
    "PATH=/usr/sbin:/usr/bin:/sbin:/bin",
    "DEBIAN_FRONTEND=noninteractive",
    "APT_LISTCHANGES_FRONTEND=none",
    "LC_ALL=C.UTF-8",
    "LANG=C.UTF-8",
    "HOME=/root",
    NULL
};

static bool file_repos_permitted(void) {
    struct stat st;
    if (lstat(ALLOW_FILE_REPOS_MARKER, &st) != 0) return false;
    return S_ISREG(st.st_mode) && st.st_uid == 0 && (st.st_mode & 0022) == 0;
}

static bool valid_pkg_name(const char *s) {
    if (!s) return false;
    size_t len = strlen(s);
    if (len < 2 || len > 128) return false;
    if (!(islower((unsigned char)s[0]) || isdigit((unsigned char)s[0]))) return false;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(islower(c) || isdigit(c) || c == '+' || c == '.' || c == '-')) return false;
    }
    return true;
}

static bool valid_repo_id(const char *s) {
    if (!s) return false;
    size_t len = strlen(s);
    if (len < 2 || len > 48) return false;
    if (!(islower((unsigned char)s[0]) || isdigit((unsigned char)s[0]))) return false;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(islower(c) || isdigit(c) || c == '-')) return false;
    }
    return true;
}

static bool valid_repo_uri(const char *s) {
    if (!s) return false;
    size_t len = strlen(s);
    if (len < 10 || len > 512) return false;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c <= 0x20 || c >= 0x7f || c == '"' || c == '\'' || c == '\\' ||
            c == '#' || c == '[' || c == ']' || c == '<' || c == '>' || c == '`') {
            return false;
        }
    }
    if (strncmp(s, "https://", 8) == 0) {
        const char *host = s + 8;
        if (!isalnum((unsigned char)host[0])) return false;
        const char *slash = strchr(host, '/');
        size_t hlen = slash ? (size_t)(slash - host) : strlen(host);
        if (hlen < 1 || hlen > 253) return false;
        if (strchr(host, '@') && (!slash || strchr(host, '@') < slash)) return false;
        return true;
    }
    if (strncmp(s, "file:///", 8) == 0 && file_repos_permitted()) {
        if (strstr(s + 7, "/../") != NULL || strcmp(s + len - 3, "/..") == 0) return false;
        return true;
    }
    return false;
}

static bool valid_suite(const char *s) {
    if (!s) return false;
    size_t len = strlen(s);
    if (len < 1 || len > 64) return false;
    if (!isalnum((unsigned char)s[0])) return false;
    if (s[len - 1] == '/') return false;
    if (strstr(s, "..") != NULL) return false;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(isalnum(c) || c == '.' || c == '_' || c == '-' || c == '/')) return false;
    }
    return true;
}

static bool valid_fwupd_device_id(const char *s) {
    if (!s) return false;
    size_t len = strlen(s);
    if (len < 16 || len > 64) return false;
    unsigned char first = (unsigned char)s[0];
    if (!((first >= '0' && first <= '9') || (first >= 'a' && first <= 'f'))) return false;
    if (s[len - 1] == '-') return false;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || c == '-')) return false;
        if (c == '-' && i > 0 && s[i - 1] == '-') return false;
    }
    return true;
}

static bool valid_fwupd_version(const char *s) {
    if (!s) return false;
    size_t len = strlen(s);
    if (len < 1 || len > 64) return false;
    if (!isalnum((unsigned char)s[0])) return false;
    if (strstr(s, "..") != NULL) return false;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(isalnum(c) || c == '.' || c == '_' || c == '-' || c == '+' || c == ':')) return false;
    }
    return true;
}

static bool parse_components(const char *csv, char *out, size_t out_size) {
    if (!csv || !out || out_size < 4) return false;
    size_t len = strlen(csv);
    if (len < 1 || len > 256) return false;
    char buf[260];
    memcpy(buf, csv, len + 1);
    out[0] = '\0';
    int count = 0;
    char *save = NULL;
    for (char *tok = strtok_r(buf, ", ", &save); tok != NULL; tok = strtok_r(NULL, ", ", &save)) {
        size_t tlen = strlen(tok);
        if (tlen < 1 || tlen > 32 || !isalnum((unsigned char)tok[0])) return false;
        for (size_t i = 0; i < tlen; i++) {
            unsigned char c = (unsigned char)tok[i];
            if (!(isalnum(c) || c == '.' || c == '_' || c == '-')) return false;
        }
        if (count >= 8) return false;
        if (count > 0) {
            if (strlen(out) + 1 >= out_size) return false;
            strcat(out, " ");
        }
        if (strlen(out) + tlen + 1 >= out_size) return false;
        strcat(out, tok);
        count++;
    }
    return count > 0;
}

static void emit_stage(const char *stage) {
    fprintf(stderr, "@@LUMEN_STORE:STAGE:%s\n", stage);
    fflush(stderr);
}

// The locks of the package system: the one every package manager takes before
// it changes packages, dpkg's own, and the one taken to change the software lists.
#define FRONTEND_LOCK "/var/lib/dpkg/lock-frontend"
#define DPKG_LOCK "/var/lib/dpkg/lock"
#define LISTS_LOCK "/var/lib/apt/lists/lock"

// Says who holds this lock, if anyone does. A lock whose owner cannot be
// named is held all the same. Never for a lock this process holds itself:
// closing any descriptor of a file lets go of the process's own lock on it.
static bool report_lock(const char *path) {
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    struct flock fl;
    memset(&fl, 0, sizeof(fl));
    fl.l_type = F_WRLCK;
    fl.l_whence = SEEK_SET;
    bool held = fcntl(fd, F_GETLK, &fl) == 0 && fl.l_type != F_UNLCK;
    close(fd);
    if (!held) return false;
    char comm[64] = "";
    if (fl.l_pid > 0) {
        char proc_path[64];
        snprintf(proc_path, sizeof(proc_path), "/proc/%ld/comm", (long)fl.l_pid);
        int cfd = open(proc_path, O_RDONLY | O_CLOEXEC);
        ssize_t n = cfd < 0 ? 0 : read(cfd, comm, sizeof(comm) - 1);
        if (cfd >= 0) close(cfd);
        comm[n > 0 ? n : 0] = '\0';
        for (ssize_t k = 0; k < n; k++) {
            unsigned char ch = (unsigned char)comm[k];
            if (ch < 0x20 || ch >= 0x7f || ch == ':') {
                comm[k] = '\0';
                break;
            }
        }
        fprintf(stderr, "@@LUMEN_STORE:LOCK:%ld:%s\n", (long)fl.l_pid, comm[0] ? comm : "apt");
    } else {
        fprintf(stderr, "@@LUMEN_STORE:LOCK::\n");
    }
    fflush(stderr);
    return true;
}

// Says who is at work on the package system, if anyone is.
static bool report_apt_locks(void) {
    return report_lock(FRONTEND_LOCK) || report_lock(DPKG_LOCK) || report_lock(LISTS_LOCK);
}

// The requester's cancel line. Store starts the helper with a pipe as standard
// input and never writes to it. Closing it is the request to stop. A helper
// started any other way has no such line and cannot be cancelled.
static int cancel_fd = -1;

// A line that reports an error, such as the wrong end of a pipe, counts as a
// request too: it could never carry one, and waiting on it would not wait.
static bool cancel_requested(void) {
    if (cancel_fd < 0) return false;
    struct pollfd line = { .fd = cancel_fd, .events = POLLIN };
    return poll(&line, 1, 0) > 0 && (line.revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL));
}

static int cancelled(void) {
    fprintf(stderr, "Stopped before anything was changed, as asked.\n");
    return STORE_CANCELLED;
}

// The point of no return, asked once and here only. Either the requester had
// cancelled by now and nothing is changed, or the run goes on whole and a
// cancel that comes later is never looked at. Nothing else decides this.
static bool begin_changes(void) {
    if (cancel_requested()) return false;
    cancel_fd = -1;
    emit_stage("committing");
    return true;
}

// Another package manager may be at work, most often Debian's own automatic
// updates. Wait for it before the plan is compared, so that what is compared
// is what will be applied. Nothing is changed while waiting, so this is where
// a cancel is honored. One limit covers every wait of a run, and it is looked
// at on every pass, so a lock that is free whenever it is asked about and
// taken again a moment later cannot keep the helper at it for longer.
// Returns 0 when the locks are free, or the status to leave with.
static int wait_for_package_managers(void) {
    static struct timespec deadline;
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    if (!deadline.tv_sec) {
        deadline = now;
        deadline.tv_sec += STORE_LOCK_WAIT;
    }
    for (bool waited = false; ; waited = true) {
        if (cancel_requested()) return cancelled();
        clock_gettime(CLOCK_MONOTONIC, &now);
        if (now.tv_sec >= deadline.tv_sec) {
            fprintf(stderr, "Another program was still installing software. Nothing was changed.\n");
            return STORE_BUSY;
        }
        if (!report_apt_locks()) {
            // Back to checking, for whoever is watching.
            if (waited) emit_stage("verifying");
            return 0;
        }
        struct pollfd line = { .fd = cancel_fd, .events = POLLIN };
        if (cancel_fd < 0) sleep(2);
        else poll(&line, 1, 2000);
    }
}

// A resource limit of the caller's is raised to `least` where it is below it.
// Root may raise the ceiling too. Where it may not, as in a container that
// has its own accounts, the limit goes as high as the ceiling allows.
static void at_least(int which, rlim_t least) {
    struct rlimit limit;
    if (getrlimit(which, &limit) != 0) return;
    if (limit.rlim_cur == RLIM_INFINITY || (least != RLIM_INFINITY && limit.rlim_cur >= least)) return;
    bool low_ceiling = limit.rlim_max != RLIM_INFINITY && (least == RLIM_INFINITY || limit.rlim_max < least);
    struct rlimit raised = { least, low_ceiling ? least : limit.rlim_max };
    if (setrlimit(which, &raised) != 0) {
        raised.rlim_cur = raised.rlim_max = limit.rlim_max;
        setrlimit(which, &raised);
    }
}

// A caller chooses which signals it blocks and ignores, which files it has
// open, its resource limits and its interval timers, and a program it starts
// inherits all five, through sudo and pkexec too. The limits here count on
// SIGALRM, ending a setup step on SIGTERM, and every status on SIGCHLD being
// delivered. A file left open would be open in APT, dpkg and every package
// script as well. A small limit on file size, processor time or open files
// would end the reviewed run part-way, in dpkg or in a script, and a timer
// that was already running would end the helper while they go on. The limits
// are those desktop/region_formats.py gives its helper.
static void inherit_nothing(void) {
    sigset_t none;
    sigemptyset(&none);
    sigprocmask(SIG_SETMASK, &none, NULL);
    for (int sig = 1; sig < NSIG; sig++)
        if (sig != SIGKILL && sig != SIGSTOP) signal(sig, SIG_DFL);
    static const struct itimerval never;
    for (int timer = ITIMER_REAL; timer <= ITIMER_PROF; timer++) setitimer(timer, &never, NULL);
    static const int unlimited[] = { RLIMIT_FSIZE, RLIMIT_CPU, RLIMIT_AS, RLIMIT_DATA, RLIMIT_NPROC };
    for (size_t i = 0; i < sizeof(unlimited) / sizeof(*unlimited); i++) at_least(unlimited[i], RLIM_INFINITY);
    at_least(RLIMIT_STACK, 8 << 20);
    at_least(RLIMIT_NOFILE, 1024);
    struct rlimit core;
    if (getrlimit(RLIMIT_CORE, &core) == 0) {
        core.rlim_cur = 0;
        setrlimit(RLIMIT_CORE, &core);
    }
    if (close_range(3, ~0U, 0) != 0) {
        long limit = sysconf(_SC_OPEN_MAX);
        for (int fd = 3; fd < (limit > 0 && limit < 1 << 20 ? limit : 1 << 20); fd++) close(fd);
    }
}

static void ensure_standard_fds(void) {
    for (int fd = 0; fd <= 2; fd++) {
        if (fcntl(fd, F_GETFD) < 0 && errno == EBADF) {
            int null_fd = open("/dev/null", fd == 0 ? O_RDONLY : O_WRONLY);
            if (null_fd < 0) _exit(126);
            if (null_fd != fd) {
                if (dup2(null_fd, fd) < 0) _exit(126);
                close(null_fd);
            }
        }
    }
}

static void redirect_stdin_devnull(void) {
    int null_fd = open("/dev/null", O_RDONLY);
    if (null_fd < 0) _exit(126);
    if (null_fd != STDIN_FILENO) {
        if (dup2(null_fd, STDIN_FILENO) < 0) _exit(126);
        close(null_fd);
    }
}

static int run_exec(const char *path, char *const argv[], int stdout_fd) {
    pid_t pid = fork();
    if (pid < 0) {
        perror("fork");
        return 127;
    }
    if (pid == 0) {
        if (stdout_fd >= 0) {
            if (stdout_fd != STDOUT_FILENO) {
                if (dup2(stdout_fd, STDOUT_FILENO) < 0) _exit(126);
                close(stdout_fd);
            }
        }
        redirect_stdin_devnull();
        execve(path, argv, SAFE_ENV);
        fprintf(stderr, "execve(%s) failed: %s\n", path, strerror(errno));
        _exit(127);
    }
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return 127;
    }
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 1;
}

static int exit_status(pid_t pid) {
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return 127;
    }
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 1;
}

// Becomes another program, which reports its progress on descriptor 3 and
// has nothing to read. Returns only if that failed.
static void become(char *const argv[], int progress) {
    redirect_stdin_devnull();
    if (progress == 3) {
        if (fcntl(3, F_SETFD, 0) < 0) return;
    } else if (dup2(progress, 3) < 0) return;
    execve(argv[0], argv, SAFE_ENV);
    fprintf(stderr, "execve(%s) failed: %s\n", argv[0], strerror(errno));
}

// A question about a configuration file has nobody to answer it here, and
// dpkg would stop at it with the package half set up. So it is told the
// answer a person who was not asked would want: keep the file as they have
// it, and take the new one only where they never changed the old. The new
// one is left beside it (.dpkg-dist).
#define KEEP_CONFIGURATION "--force-confdef", "--force-confold"

// Becomes APT. A run that changes packages does not wait for a lock (see
// attempt). A refresh of the lists may wait half a minute.
static void exec_apt(char *const base_argv[], bool changing, int progress) {
    char *apt_argv[PLAN_ARGV + 12];
    size_t out = 0;
    apt_argv[out++] = base_argv[0];
    apt_argv[out++] = "-o";
    apt_argv[out++] = "APT::Status-Fd=3";
    apt_argv[out++] = "-o";
    apt_argv[out++] = changing ? "DPkg::Lock::Timeout=0" : "DPkg::Lock::Timeout=30";
    if (changing) {
        static char *const keep[] = { KEEP_CONFIGURATION };
        for (size_t i = 0; i < sizeof(keep) / sizeof(*keep); i++) {
            static char option[2][48];
            snprintf(option[i], sizeof(option[i]), "Dpkg::Options::=%s", keep[i]);
            apt_argv[out++] = "-o";
            apt_argv[out++] = option[i];
        }
    }
    for (size_t i = 1; base_argv[i] != NULL; i++) {
        if (out + 1 >= sizeof(apt_argv) / sizeof(apt_argv[0])) return;
        apt_argv[out++] = base_argv[i];
    }
    apt_argv[out] = NULL;
    become(apt_argv, progress);
}

// Becomes dpkg, to set up every package that was unpacked and not set up, or
// whose setup was cut off. It takes no name from anyone, installs nothing new
// and removes nothing, and it is what clears dpkg's journal of a run that was
// interrupted. Run again after it was itself interrupted, it goes on from
// where that left the packages.
static void exec_setup(int progress) {
    char *argv[] = { "/usr/bin/dpkg", "--status-fd", "3", KEEP_CONFIGURATION, "--configure", "--pending", NULL };
    become(argv, progress);
}

// A setup step that does not end. The requester may ask, after the run has
// begun, for the step that is running now to be stopped: the processes dpkg
// started for it are told to end, and ended if they have not after a while.
// dpkg itself is never signalled. It records that the package's setup failed,
// which is the state the package was in before, and goes on with the others.
// Programs a step started that no longer belong to it, such as a service,
// are not among dpkg's descendants and are left alone.
//
// Each process is held by a descriptor of the process itself, not by its
// number, which another process may be given once this one has ended. A
// number read from the list is only believed if the process behind the
// descriptor says the same parent: that also throws out a number the read
// cut short, where a process has more children than the 2,047 bytes hold.
static int stopping[64];
static size_t stopping_count;
static time_t stopping_until;

// The parent of this process, or 0 if it is gone.
static pid_t parent_of(pid_t pid) {
    char path[64], text[1024];
    snprintf(path, sizeof(path), "/proc/%ld/stat", (long)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    ssize_t n = read(fd, text, sizeof(text) - 1);
    close(fd);
    if (n <= 0) return 0;
    text[n] = '\0';
    // The name may hold anything. The state and the parent follow its last bracket.
    char *field = strrchr(text, ')');
    long parent = 0;
    return field && sscanf(field + 1, " %*c %ld", &parent) == 1 ? (pid_t)parent : 0;
}

static void collect_step(pid_t parent, int depth) {
    char path[96], text[2048];
    snprintf(path, sizeof(path), "/proc/%ld/task/%ld/children", (long)parent, (long)parent);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return;
    ssize_t n = read(fd, text, sizeof(text) - 1);
    close(fd);
    if (n <= 0) return;
    text[n] = '\0';
    char *rest = text;
    for (char *word; (word = strsep(&rest, " \n")) != NULL; ) {
        long pid = strtol(word, NULL, 10);
        if (pid <= 1 || stopping_count >= sizeof(stopping) / sizeof(*stopping)) continue;
        int held = pidfd_open((pid_t)pid, 0);  // closed on execve by itself
        if (held < 0) continue;
        if (parent_of((pid_t)pid) != parent) {
            close(held);
            continue;
        }
        stopping[stopping_count++] = held;
        if (depth < 16) collect_step((pid_t)pid, depth + 1);
    }
}

static void forget_step(void) {
    while (stopping_count) close(stopping[--stopping_count]);
}

static void stop_setup_step(pid_t dpkg) {
    forget_step();
    collect_step(dpkg, 0);
    for (size_t i = 0; i < stopping_count; i++) pidfd_send_signal(stopping[i], SIGTERM, NULL, 0);
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    stopping_until = now.tv_sec + STORE_STOP_GRACE;
    fprintf(stderr, stopping_count ? "The setup step that was running was asked to stop.\n"
                                   : "No setup step was running.\n");
}

static void end_stopped_step(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    if (!stopping_count || now.tv_sec < stopping_until) return;
    // Only what was told to stop: a process that has ended since is not found again.
    for (size_t i = 0; i < stopping_count; i++) pidfd_send_signal(stopping[i], SIGKILL, NULL, 0);
    forget_step();
}

// Passes a run's progress on to the requester line by line, until the run
// closes its end. `watch_locks` is for an APT that may be waiting for a lock:
// until it says something, who holds the lock is said for it. `setup` is a
// dpkg that is setting packages up: a byte on the requester's line then asks
// for the step that is running to be stopped. A line that is closed asks for
// nothing, because Store may simply have been closed while the run goes on.
static void relay_status(int progress, bool watch_locks, pid_t setup) {
    char line_buf[1024];
    size_t line_len = 0;
    bool saw_status = false;
    struct pollfd watched[2] = {
        { .fd = progress, .events = POLLIN },
        { .fd = setup > 0 ? cancel_fd : -1, .events = POLLIN },
    };
    for (;;) {
        int pr = poll(watched, 2, stopping_count ? 1000 : saw_status || !watch_locks ? -1 : 1500);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        end_stopped_step();
        if (pr == 0) {
            if (!saw_status && watch_locks) report_apt_locks();
            continue;
        }
        if (watched[1].revents) {
            char asked;
            if ((watched[1].revents & POLLIN) && read(watched[1].fd, &asked, 1) == 1) stop_setup_step(setup);
            else watched[1].fd = -1;
        }
        if (!watched[0].revents) continue;
        char chunk[512];
        ssize_t n = read(progress, chunk, sizeof(chunk));
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            break;
        }
        saw_status = true;
        for (ssize_t i = 0; i < n; i++) {
            char c = chunk[i];
            if (c == '\r') continue;
            if (c == '\n') {
                line_buf[line_len] = '\0';
                if (line_len > 0) {
                    fprintf(stderr, "@@LUMEN_STORE:APT_STATUS:%s\n", line_buf);
                    fflush(stderr);
                }
                line_len = 0;
            } else if (line_len + 1 < sizeof(line_buf)) {
                line_buf[line_len++] = c;
            }
        }
    }
    if (line_len > 0) {
        line_buf[line_len] = '\0';
        fprintf(stderr, "@@LUMEN_STORE:APT_STATUS:%s\n", line_buf);
        fflush(stderr);
    }
    close(progress);
    forget_step();
}

// APT for the software lists. It may wait half a minute for a lock. It needs
// no password, and it holds the lists' lock while it writes to standard
// output: to the relay's pipe (work_behind_a_relay), never to a requester
// that could leave it unread.
static int run_apt_with_status(char *const base_argv[]) {
    report_apt_locks();
    int status_pipe[2];
    if (pipe2(status_pipe, O_CLOEXEC) != 0) {
        return run_exec(base_argv[0], base_argv, -1);
    }

    pid_t pid = fork();
    if (pid < 0) {
        perror("fork");
        close(status_pipe[0]);
        close(status_pipe[1]);
        return 127;
    }
    if (pid == 0) {
        exec_apt(base_argv, false, status_pipe[1]);
        _exit(127);
    }
    close(status_pipe[1]);
    relay_status(status_pipe[0], true, 0);
    return exit_status(pid);
}

static bool verify_keyring_file(const char *path, bool *is_armored) {
    struct stat st;
    if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > MAX_KEY_BYTES) {
        fprintf(stderr, "Keyring must be an existing regular file (1 B .. 1 MiB).\n");
        return false;
    }
    FILE *f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "Unable to read keyring file: %s\n", strerror(errno));
        return false;
    }
    char head[64];
    size_t n = fread(head, 1, sizeof(head) - 1, f);
    fclose(f);
    head[n] = '\0';
    *is_armored = (strstr(head, "-----BEGIN PGP PUBLIC KEY BLOCK-----") != NULL);

    int pipefd[2];
    if (pipe2(pipefd, O_CLOEXEC) != 0) return false;
    char *argv[] = {
        "/usr/bin/gpg", "--batch", "--no-tty", "--show-keys", "--with-colons", (char *)path, NULL
    };
    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return false;
    }
    if (pid == 0) {
        redirect_stdin_devnull();
        close(pipefd[0]);
        if (dup2(pipefd[1], STDOUT_FILENO) < 0) _exit(126);
        close(pipefd[1]);
        execve("/usr/bin/gpg", argv, SAFE_ENV);
        _exit(127);
    }
    close(pipefd[1]);
    char buf[8192];
    size_t total = 0;
    ssize_t r;
    while (total + 1 < sizeof(buf) && (r = read(pipefd[0], buf + total, sizeof(buf) - 1 - total)) > 0) {
        total += (size_t)r;
    }
    buf[total] = '\0';
    close(pipefd[0]);
    int status = 0;
    waitpid(pid, &status, 0);
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        fprintf(stderr, "Keyring validation failed: file is not a valid OpenPGP public key.\n");
        return false;
    }
    if (strstr(buf, "pub:") == NULL) {
        fprintf(stderr, "Keyring validation failed: no OpenPGP public key found.\n");
        return false;
    }
    return true;
}

static bool install_keyring(const char *src_path, bool is_armored, const char *dest_path) {
    if (mkdir(KEYRING_DIR, 0755) != 0 && errno != EEXIST) {
        fprintf(stderr, "Failed to create %s: %s\n", KEYRING_DIR, strerror(errno));
        return false;
    }
    char tmp_path[PATH_MAX + 32];
    int tw = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%ld", dest_path, (long)getpid());
    if (tw < 0 || (size_t)tw >= sizeof(tmp_path)) return false;
    unlink(tmp_path);

    if (is_armored) {
        char *argv[] = {
            "/usr/bin/gpg", "--batch", "--yes", "--no-tty", "--dearmor", "-o", tmp_path, (char *)src_path, NULL
        };
        if (run_exec("/usr/bin/gpg", argv, -1) != 0) {
            unlink(tmp_path);
            fprintf(stderr, "Failed to dearmor OpenPGP keyring.\n");
            return false;
        }
        chmod(tmp_path, 0644);
    } else {
        int in_fd = open(src_path, O_RDONLY);
        if (in_fd < 0) return false;
        int out_fd = open(tmp_path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0644);
        if (out_fd < 0) {
            close(in_fd);
            return false;
        }
        char buf[8192];
        ssize_t n;
        while ((n = read(in_fd, buf, sizeof(buf))) > 0) {
            ssize_t off = 0;
            while (off < n) {
                ssize_t w = write(out_fd, buf + off, (size_t)(n - off));
                if (w < 0) {
                    close(in_fd);
                    close(out_fd);
                    unlink(tmp_path);
                    return false;
                }
                off += w;
            }
        }
        close(in_fd);
        if (fsync(out_fd) != 0 || close(out_fd) != 0 || n < 0) {
            unlink(tmp_path);
            return false;
        }
    }

    if (rename(tmp_path, dest_path) != 0) {
        unlink(tmp_path);
        fprintf(stderr, "Failed to install keyring to %s: %s\n", dest_path, strerror(errno));
        return false;
    }
    return true;
}

// Reads every source again, or only the one in the file `only`. That one is
// then judged by itself, whatever state the others are in, and their lists and
// APT's index of them all are left as they were.
static int run_apt_update(const char *only) {
    emit_stage("refreshing");
    char list[PATH_MAX + 32];
    char *argv[24] = {
        "/usr/bin/apt-get",
        "-o", "Acquire::AllowInsecureRepositories=false",
        "-o", "Acquire::AllowDowngradeToInsecureRepositories=false",
        "-o", "APT::Get::AllowUnauthenticated=false",
        "-o", "APT::Update::Error-Mode=any"
    };
    size_t i = 9;
    if (only) {
        snprintf(list, sizeof(list), "Dir::Etc::sourcelist=%s", only);
        char *alone[] = {
            "-o", list, "-o", "Dir::Etc::sourceparts=/dev/null", "-o", "APT::Get::List-Cleanup=0",
            "-o", "Dir::Cache::pkgcache=", "-o", "Dir::Cache::srcpkgcache="
        };
        memcpy(argv + i, alone, sizeof(alone));
        i += sizeof(alone) / sizeof(*alone);
    }
    argv[i++] = "update";
    argv[i] = NULL;
    return run_apt_with_status(argv);
}

// Whether APT can make sense of the source files taken together. Two that
// name one place with different keys stop it from reading any of them.
static bool sources_agree(void) {
    int devnull = open("/dev/null", O_WRONLY | O_CLOEXEC);
    char *argv[] = { "/usr/bin/apt-get", "indextargets", NULL };
    int rc = run_exec(argv[0], argv, devnull);
    if (devnull >= 0) close(devnull);
    return rc == 0;
}

// The file's SHA-256 as sha256sum works it out, against the reviewed one.
static bool matches_file(char *path, const char *digest) {
    if (!digest || strlen(digest) != 64) return false;
    FILE *output = tmpfile();
    if (!output) return false;
    char *argv[] = { "/usr/bin/sha256sum", "--", path, NULL };
    int rc = run_exec(argv[0], argv, fileno(output));
    rewind(output);
    char sum[65] = "";
    bool matched = !rc && fread(sum, 1, 64, output) == 64 && !memcmp(sum, digest, 64);
    fclose(output);
    return matched;
}

static int stale(void) {
    fprintf(stderr, "The reviewed input or APT plan changed or cannot be verified. Review again.\n");
    return STORE_STALE;
}

// A reviewed plan arrives as the SHA-256 of its records (StorePlan.h), never
// as the records. The helper asks APT itself, under its own clean environment
// and after authorization, and goes on only if its records have that digest.
// So nothing the caller wrote is parsed here, a plan has no length to refuse,
// and what the helper learns about a plan it learns from its own simulation.
static bool valid_digest(const char *s) {
    if (!s || strlen(s) != 64) return false;
    for (int i = 0; i < 64; i++)
        if (!isdigit((unsigned char)s[i]) && !(s[i] >= 'a' && s[i] <= 'f')) return false;
    return true;
}

struct plan_facts {
    char digest[65];
    bool installs, removals;
    struct {
        int hits;           // records that install, or remove, this target
        char version[256];  // the version APT would install of it
    } targets[STORE_BATCH_LIMIT];
};

// Takes one record of a simulation into the digest and the facts.
// False if the named package's version is not one that can be pinned.
static bool plan_record(struct plan_facts *facts, struct store_sha256 *sum, const char *line, size_t length,
                        char *const targets[], bool removing) {
    store_plan_add(sum, line, length);
    bool installing = !strncmp(line, "Inst ", 5), deleting = !strncmp(line, "Remv ", 5) || !strncmp(line, "Purg ", 5);
    facts->installs |= installing;
    facts->removals |= deleting;
    if (!targets || !(removing ? deleting : installing)) return true;
    size_t t = 0;
    for (; targets[t]; t++) {
        size_t size = strlen(targets[t]);
        if (!strncmp(line + 5, targets[t], size) && line[5 + size] == ' ') break;
    }
    if (!targets[t]) return true;
    facts->targets[t].hits++;
    if (removing) return true;
    const char *start = strchr(line, '(');
    if (!start) return false;
    start++;
    size_t n = strcspn(start, " )\n");
    if (!n || n >= sizeof(facts->targets[t].version)) return false;
    for (size_t i = 0; i < n; i++)
        if (!isalnum((unsigned char)start[i]) && !strchr(".+-:~", start[i])) return false;
    memcpy(facts->targets[t].version, start, n);
    facts->targets[t].version[n] = '\0';
    return true;
}

// Runs one read-only simulation and reads its records as they come, however
// many there are. Only fixed commands reach execve.
static bool simulate(char *const argv[], char *const targets[], bool removing, struct plan_facts *facts) {
    memset(facts, 0, sizeof(*facts));
    int out[2];
    if (pipe2(out, O_CLOEXEC) != 0) return false;
    pid_t pid = fork();
    if (pid < 0) {
        close(out[0]);
        close(out[1]);
        return false;
    }
    if (pid == 0) {
        redirect_stdin_devnull();
        if (dup2(out[1], STDOUT_FILENO) < 0) _exit(126);
        execve(argv[0], argv, SAFE_ENV);
        _exit(127);
    }
    close(out[1]);
    FILE *records = fdopen(out[0], "r");
    struct store_sha256 sum;
    store_sha256_init(&sum);
    char *line = NULL;
    size_t capacity = 0;
    ssize_t length;
    bool sound = records != NULL;
    while (records && (length = getline(&line, &capacity, records)) >= 0)
        if (store_plan_record(line) && !plan_record(facts, &sum, line, (size_t)length, targets, removing)) sound = false;
    sound = sound && !ferror(records);
    free(line);
    if (records) fclose(records);
    else close(out[0]);
    int status = 0;
    while (waitpid(pid, &status, 0) < 0)
        if (errno != EINTR) return false;
    store_sha256_hex(&sum, facts->digest);
    return sound && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static bool reviewed(const struct plan_facts *facts, const char *digest) {
    return !strcmp(facts->digest, digest);
}

// The command for named packages, a simulation until "-s" is made "-y". `again`
// lets it install a version that is there already.
static void package_command(char *argv[PLAN_ARGV], const char *action, bool no_remove, bool again, char *const targets[]) {
    char *base[] = {
        "/usr/bin/apt-get", "-s", "--no-show-upgraded",
        "-o", "APT::Get::AllowUnauthenticated=false",
        "-o", "Acquire::AllowInsecureRepositories=false",
        "-o", "Acquire::AllowDowngradeToInsecureRepositories=false"
    };
    memcpy(argv, base, sizeof(base));
    size_t i = sizeof(base) / sizeof(*base);
    if (no_remove) argv[i++] = "--no-remove";
    if (again) argv[i++] = "--reinstall";
    if (!strcmp(action, "upgrade-pkg")) argv[i++] = "--only-upgrade";
    argv[i++] = !strcmp(action, "remove-pkg") ? "remove" : "install";
    argv[i++] = "--";
    for (size_t n = 0; targets[n]; n++) argv[i++] = targets[n];
    argv[i] = NULL;
}

// Every update at once, under one review. The narrow form of it:
// - APT's "upgrade" is used, which never removes a package, and --no-remove
//   makes that a rule of this command as well.
// - The helper's own simulation must install something and remove or purge
//   nothing, whatever digest was handed in.
// - Its records must have the reviewed digest, as for one package. No
//   package is named on the command line, so APT's automatic marks stay as
//   they were and nothing a person passes reaches APT as an option.
static bool batch_facts(const struct plan_facts *facts) {
    return facts->installs && !facts->removals;
}

// An earlier run that was cut off, as APT itself tells: dpkg writes each step
// to a numbered file here and takes it away when the step is done. While one
// is left APT refuses every change and names a command to type.
static bool dpkg_interrupted(void) {
    DIR *journal = opendir("/var/lib/dpkg/updates");
    if (!journal) return false;
    bool left = false;
    for (struct dirent *entry; !left && (entry = readdir(journal)) != NULL; ) {
        const char *c = entry->d_name;
        while (isdigit((unsigned char)*c)) c++;
        left = c != entry->d_name && !*c;
    }
    closedir(journal);
    return left;
}

// A package as dpkg-query names it, with its architecture where it has one.
static bool valid_installed_name(const char *s) {
    size_t length = strlen(s);
    if (length < 2 || length > 128 || !(islower((unsigned char)s[0]) || isdigit((unsigned char)s[0]))) return false;
    for (size_t i = 0; i < length; i++)
        if (!islower((unsigned char)s[i]) && !isdigit((unsigned char)s[i]) && !strchr("+.-:", s[i])) return false;
    return true;
}

// The packages that setting up cannot finish, as APT is to be told of them:
//   NAME    its files are only partly there, because it was cut off while it
//           was unpacked or dpkg marked it as needing to be installed again.
//           APT installs one again only if it is named.
//   NAME-   it was being removed when the run was cut off. The removal the
//           person asked for is finished, not undone.
// The names come from dpkg's own database, never from the requester.
// Returns how many, or -1 if they cannot be listed or are too many to name.
static int broken_packages(char names[REPAIR_NAMES][136]) {
    int out[2];
    if (pipe2(out, O_CLOEXEC) != 0) return -1;
    pid_t pid = fork();
    if (pid < 0) {
        close(out[0]);
        close(out[1]);
        return -1;
    }
    if (pid == 0) {
        char *argv[] = { "/usr/bin/dpkg-query", "-W", "-f=${db:Status-Abbrev}\t${binary:Package}\n", NULL };
        redirect_stdin_devnull();
        if (dup2(out[1], STDOUT_FILENO) < 0) _exit(126);
        execve(argv[0], argv, SAFE_ENV);
        _exit(127);
    }
    close(out[1]);
    FILE *list = fdopen(out[0], "r");
    int count = list ? 0 : -1;
    char line[512];
    while (list && fgets(line, sizeof(line), list)) {
        // Three letters: what is wanted, what is there, and R for "install again".
        char *name = strchr(line, '\t');
        if (!name || name - line < 3) continue;
        bool again = line[2] == 'R';
        bool leaving = !again && strchr("rp", line[0]) && strchr("HUFWt", line[1]);
        if (!again && !leaving && line[1] != 'H') continue;
        name++;
        name[strcspn(name, "\n")] = '\0';
        if (count < 0 || count >= REPAIR_NAMES || !valid_installed_name(name)) {
            count = -1;
            continue;
        }
        snprintf(names[count++], 136, "%s%s", name, leaving ? "-" : "");
    }
    if (list) fclose(list);
    else close(out[0]);
    return exit_status(pid) == 0 ? count : -1;
}

// The command that carries out the reviewed plan, as a simulation until "-s"
// is made "-y". False if what it would do is not what was reviewed.
// For named packages, or one local file:
// 1. Simulate the request as Store did. Its records must have the reviewed
//    digest. From them, and not from the caller, come the version to pin and
//    whether anything is removed.
// 2. Constrain the real invocation as well: the reviewed version and no
//    other, and no removal unless one was reviewed. Simulate exactly that
//    command and compare again.
//
// A repair is the plan APT makes to put right what setting up could not: the
// packages that are only partly there are installed again and those that were
// being removed are removed, by the names dpkg gives (broken_packages), and
// what else is broken is left to APT. It may install and remove,
// so it is reviewed like any change and must have the reviewed digest. A plan
// that would only set packages up again is no repair and is refused.
static bool reviewed_command(char *argv[PLAN_ARGV], const char *action, char *const targets[], const char *digest) {
    struct plan_facts asked, constrained;
    if (!strcmp(action, "repair")) {
        static char names[REPAIR_NAMES][136];
        int count = broken_packages(names);
        if (count < 0) return false;
        char *repair[] = {
            "/usr/bin/apt-get", "-s", "--no-show-upgraded",
            "-o", "APT::Get::AllowUnauthenticated=false",
            "-o", "Acquire::AllowInsecureRepositories=false",
            "-o", "Acquire::AllowDowngradeToInsecureRepositories=false",
            "--fix-broken"
        };
        memcpy(argv, repair, sizeof(repair));
        size_t i = sizeof(repair) / sizeof(*repair);
        if (count) argv[i++] = "--reinstall";
        argv[i++] = "install";
        if (count) argv[i++] = "--";
        for (int n = 0; n < count; n++) argv[i++] = names[n];
        argv[i] = NULL;
        return simulate(argv, NULL, false, &asked) && (asked.installs || asked.removals) && reviewed(&asked, digest);
    }
    if (!strcmp(action, "upgrade-all")) {
        char *batch[] = {
            "/usr/bin/apt-get", "-s", "--no-show-upgraded",
            "-o", "APT::Get::AllowUnauthenticated=false",
            "-o", "Acquire::AllowInsecureRepositories=false",
            "-o", "Acquire::AllowDowngradeToInsecureRepositories=false",
            "--no-remove", "--with-new-pkgs", "upgrade", NULL
        };
        memcpy(argv, batch, sizeof(batch));
        return simulate(argv, NULL, false, &asked) && batch_facts(&asked) && reviewed(&asked, digest);
    }
    bool remove = !strcmp(action, "remove-pkg"), local = !strcmp(action, "install-deb");
    // A package that was cut off while it was unpacked, and that no source
    // has, can only be installed again from its file. APT takes the file for
    // "already the newest version" unless it is told to install it again.
    bool again = false;
    if (local) {
        static char names[REPAIR_NAMES][136];
        int count = broken_packages(names);
        for (int n = 0; n < count; n++) again |= names[n][strlen(names[n]) - 1] != '-';
    }
    package_command(argv, action, false, again, targets);
    if (!simulate(argv, local ? NULL : targets, remove, &asked) || !reviewed(&asked, digest)) return false;
    // Every name must occur exactly once in the requested direction. Pin
    // each install to the version seen here. argv outlives this function.
    static char versions[STORE_BATCH_LIMIT][128 + 1 + 256];
    char *pinned[STORE_BATCH_LIMIT + 1] = { NULL };
    bool pin = !local && !remove;
    for (size_t n = 0; !local && targets[n]; n++) {
        if (asked.targets[n].hits != 1) return false;
        if (!pin) continue;
        pinned[n] = versions[n];
        int length = snprintf(pinned[n], sizeof(versions[n]), "%s=%s", targets[n], asked.targets[n].version);
        if (length < 0 || (size_t)length >= sizeof(versions[n])) return false;
    }
    if (pin || !asked.removals) {
        package_command(argv, action, !asked.removals, again, pin ? pinned : targets);
        if (!simulate(argv, NULL, false, &constrained) || !reviewed(&constrained, digest)) return false;
    }
    return true;
}

// Takes the two locks that keep the package system as it is: the one every
// package manager takes before it changes packages, and the one that is
// taken to change the software lists. Returns 0 with both held, 1 if another
// program has one, and -1 if they cannot be taken at all.
//
// They are the record locks APT and dpkg use themselves. Such a lock belongs
// to the process and outlives execve, so the process that takes them here and
// then becomes APT holds them without a break: APT asks for the first again
// and is given what its process already has. The descriptors stay open on
// purpose, above the one APT reports on, because closing one would drop its
// lock. They are let go when the process ends. That is also why they are not
// marked close-on-exec, which would close them in APT or dpkg itself. So the
// scripts dpkg starts for "finish" have them open too. A script is root and
// could open the two files itself, and nothing it does with its copies moves
// the locks, which belong to dpkg's process. APT marks every file it was not
// told to keep close-on-exec before it starts dpkg, so there they stop at APT.
static int hold_package_system(void) {
    static const char *const locks[] = { FRONTEND_LOCK, LISTS_LOCK };
    for (size_t i = 0; i < sizeof(locks) / sizeof(*locks); i++) {
        int low = open(locks[i], O_RDWR | O_CREAT | O_NOFOLLOW | O_NOCTTY | O_CLOEXEC, 0640);
        if (low < 0) return -1;
        int fd = fcntl(low, F_DUPFD, 4);
        close(low);
        if (fd < 0) return -1;
        struct flock whole = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
        if (fcntl(fd, F_SETLK, &whole) != 0) return errno == EACCES || errno == EAGAIN ? 1 : -1;
    }
    return 0;
}

// One attempt at a reviewed change, in a process of its own that ends as APT:
// 1. Hold the package system still. If another program got there first, say
//    so and leave with nothing done.
// 2. Leave if an earlier run was cut off (dpkg_interrupted): APT would refuse
//    the change and tell the person to type a command. Store offers to
//    finish that run first.
// 3. Simulate and compare (reviewed_command) with the locks held.
// 4. Pass the point of no return, or leave because a cancel was asked.
// 5. Become APT, still holding the locks, with "-s" made "-y". APT is told
//    not to wait for a lock: the only one it could find taken is dpkg's own,
//    by a program that ignores the lock all others take first.
// So no package manager that keeps to the locks can change packages or lists
// between the comparison and the run. This process relays APT's progress.
// "finish" is the one action with nothing reviewed: it only sets up what an
// earlier run left (exec_setup), so steps 2 and 3 do not apply to it, and the
// process ends as dpkg. Whatever runs from here cannot ask on the terminal
// the helper was started from: the process leaves its session first. dpkg
// started here for "finish" has no terminal at all. APT gives the dpkg it
// starts a pseudo-terminal of its own, for what dpkg prints. Nobody types on
// that one, and a script that read from it would wait until the run is ended.
// False if another program had a lock, which means: wait again. Otherwise
// *status is how the attempt ended.
static bool attempt(const char *action, char *const targets[], const char *digest, int *status) {
    int began[2], progress[2];
    *status = 127;
    if (pipe2(began, O_CLOEXEC) != 0) return true;
    if (pipe2(progress, O_CLOEXEC) != 0) {
        close(began[0]);
        close(began[1]);
        return true;
    }
    pid_t pid = fork();
    if (pid < 0) {
        perror("fork");
        close(began[0]);
        close(began[1]);
        close(progress[0]);
        close(progress[1]);
        return true;
    }
    if (pid == 0) {
        close(began[0]);
        close(progress[0]);
        // From here on the locks are held, and every other package manager
        // is kept out. So the time until the run begins is bounded, whatever
        // the simulations or the requester's line take.
        alarm(STORE_HOLD_LIMIT);
        setsid();
#ifdef STORE_TEST_PAUSE_MS  // for store/auth-test: time for another program to get in first
        usleep(STORE_TEST_PAUSE_MS * 1000);
#endif
        int held = hold_package_system();
        if (held < 0) {
            fprintf(stderr, "The package system's locks cannot be taken: %s\n", strerror(errno));
            _exit(1);
        }
        // dpkg's own lock is asked about as well, for a program that takes
        // only that one. The two held here are not: see report_lock.
        if (held > 0 || report_lock(DPKG_LOCK)) {
            (void)!write(began[1], "R", 1);
            _exit(0);
        }
        bool finishing = !strcmp(action, "finish");
        if (!finishing && dpkg_interrupted()) {
            fprintf(stderr, "An earlier installation was left half-way and has to be finished first. Nothing was changed.\n");
            _exit(STORE_UNFINISHED);
        }
        char *argv[PLAN_ARGV];
        if (!finishing && !reviewed_command(argv, action, targets, digest)) _exit(stale());
#ifdef STORE_TEST_PAUSE_MS  // and time to see that nobody can
        usleep(STORE_TEST_PAUSE_MS * 1000);
#endif
        if (!begin_changes()) _exit(cancelled());
        alarm(0);
        if (finishing) exec_setup(progress[1]);
        else {
            argv[1] = "-y";
            exec_apt(argv, true, progress[1]);
        }
        _exit(127);
    }
    close(began[1]);
    close(progress[1]);
    // Ends when the other process becomes APT or leaves.
    char said = 0;
    while (read(began[0], &said, 1) < 0 && errno == EINTR) {}
    close(began[0]);
    relay_status(progress[0], false, !strcmp(action, "finish") ? pid : 0);
    *status = exit_status(pid);
    if (*status == 128 + SIGALRM) {
        fprintf(stderr, "Checking the plan took too long to keep other programs waiting. Nothing was changed.\n");
        *status = 1;
    }
    return said != 'R';
}

// A reviewed package change: named packages, one local file, every update or a
// repair. Or "finish", which has no plan and no digest. Wait for other
// package managers, where a cancel is honored, then attempt it, and wait
// again if one of them took a lock in between.
static int apply_plan(const char *action, char *const targets[], const char *digest) {
    if (strcmp(action, "finish") && !valid_digest(digest)) return stale();
    for (;;) {
        int status = wait_for_package_managers();
        if (status || attempt(action, targets, digest, &status)) return status;
    }
}

static int cmd_install_deb(const char *raw_path, const char *digest) {
    if (!raw_path || raw_path[0] != '/') {
        fprintf(stderr, "Local package path must be an absolute path.\n");
        return 2;
    }
    char resolved[PATH_MAX];
    if (!realpath(raw_path, resolved)) {
        fprintf(stderr, "Cannot resolve local package path: %s\n", strerror(errno));
        return 2;
    }
    size_t len = strlen(resolved);
    if (len < 5 || strcmp(resolved + len - 4, ".deb") != 0) {
        fprintf(stderr, "Local package must have a .deb extension.\n");
        return 2;
    }
    struct stat st;
    if (stat(resolved, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > MAX_DEB_BYTES) {
        fprintf(stderr, "Local package must be a readable regular .deb file.\n");
        return 2;
    }
    int devnull = open("/dev/null", O_WRONLY);
    char *check_argv[] = { "/usr/bin/dpkg-deb", "--info", "--", resolved, NULL };
    int ok = run_exec("/usr/bin/dpkg-deb", check_argv, devnull);
    if (devnull >= 0) close(devnull);
    if (ok != 0) {
        fprintf(stderr, "File is not a valid Debian (.deb) archive.\n");
        return 2;
    }
    return apply_plan("install-deb", (char *[]){ resolved, NULL }, digest);
}

static int cmd_add_repo(const char *id, const char *uri, const char *suite,
                        const char *components_csv, const char *raw_keyring) {
    if (!valid_repo_id(id)) {
        fprintf(stderr, "Invalid repository ID (use lowercase letters, digits, hyphens; 2-48 chars).\n");
        return 2;
    }
    if (!valid_repo_uri(uri)) {
        fprintf(stderr, "Invalid or unsupported repository URI (HTTPS required).\n");
        return 2;
    }
    if (!valid_suite(suite)) {
        fprintf(stderr, "Invalid repository suite.\n");
        return 2;
    }
    char components[300];
    if (!parse_components(components_csv, components, sizeof(components))) {
        fprintf(stderr, "Invalid repository components.\n");
        return 2;
    }
    if (!raw_keyring || raw_keyring[0] != '/') {
        fprintf(stderr, "A valid OpenPGP signing keyring file path is required (unsigned repositories are rejected).\n");
        return 2;
    }
    char keyring_real[PATH_MAX];
    if (!realpath(raw_keyring, keyring_real)) {
        fprintf(stderr, "Cannot resolve signing keyring path: %s\n", strerror(errno));
        return 2;
    }
    bool is_armored = false;
    if (!verify_keyring_file(keyring_real, &is_armored)) {
        return 2;
    }

    char keyring_dest[PATH_MAX];
    char sources_dest[PATH_MAX];
    char sources_tmp[PATH_MAX + 32];
    snprintf(keyring_dest, sizeof(keyring_dest), "%s/lumen-store-%s.gpg", KEYRING_DIR, id);
    snprintf(sources_dest, sizeof(sources_dest), "%s/lumen-store-%s.sources", SOURCES_DIR, id);
    struct stat existing;
    if (lstat(sources_dest, &existing) == 0 || lstat(keyring_dest, &existing) == 0) {
        fprintf(stderr, "Repository ID already exists. Choose a different ID.\n");
        return 2;
    }
    bool agreed = sources_agree();
    int sw = snprintf(sources_tmp, sizeof(sources_tmp), "%s.tmp.%ld", sources_dest, (long)getpid());
    if (sw < 0 || (size_t)sw >= sizeof(sources_tmp)) return 1;

    emit_stage("committing");
    if (!install_keyring(keyring_real, is_armored, keyring_dest)) {
        return 1;
    }

    unlink(sources_tmp);
    int fd = open(sources_tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0644);
    if (fd < 0) {
        unlink(keyring_dest);
        fprintf(stderr, "Failed to create source file: %s\n", strerror(errno));
        return 1;
    }
    FILE *fp = fdopen(fd, "w");
    if (!fp) {
        close(fd);
        unlink(sources_tmp);
        unlink(keyring_dest);
        return 1;
    }
    fprintf(fp,
        "# Managed by LumenStore\n"
        "Types: deb\n"
        "URIs: %s\n"
        "Suites: %s\n"
        "Components: %s\n"
        "Signed-By: %s\n",
        uri, suite, components, keyring_dest);
    if (fflush(fp) != 0 || fsync(fileno(fp)) != 0 || fclose(fp) != 0) {
        unlink(sources_tmp);
        unlink(keyring_dest);
        fprintf(stderr, "Failed to write repository source file.\n");
        return 1;
    }
    if (rename(sources_tmp, sources_dest) != 0) {
        unlink(sources_tmp);
        unlink(keyring_dest);
        fprintf(stderr, "Failed to install repository source file: %s\n", strerror(errno));
        return 1;
    }

    printf("Validating signed repository %s (%s %s)...\n", id, uri, suite);
    fflush(stdout);
    int rc = run_apt_update(sources_dest);
    if (rc == 0 && agreed && !sources_agree()) rc = 1;
    if (rc != 0) {
        fprintf(stderr, "Repository verification failed (rolling back %s).\n", id);
        unlink(sources_dest);
        unlink(keyring_dest);
        return rc;
    }
    printf("Added verified repository lumen-store-%s.\n", id);
    fflush(stdout);
    // It stays, whatever the others do. What APT says about them is for Store to pass on.
    if (run_apt_update(NULL) != 0) printf("Another source could not be read. It does not affect lumen-store-%s.\n", id);
    return 0;
}

static int cmd_remove_repo(const char *id, const char *digest) {
    if (!valid_repo_id(id)) {
        fprintf(stderr, "Invalid repository ID.\n");
        return 2;
    }
    char keyring_dest[PATH_MAX];
    char sources_dest[PATH_MAX];
    snprintf(keyring_dest, sizeof(keyring_dest), "%s/lumen-store-%s.gpg", KEYRING_DIR, id);
    snprintf(sources_dest, sizeof(sources_dest), "%s/lumen-store-%s.sources", SOURCES_DIR, id);

    if (!matches_file(sources_dest, digest)) return stale();
    emit_stage("committing");
    if (unlink(sources_dest) != 0) {
        fprintf(stderr, "Store-managed repository '%s' not found: %s\n", id, strerror(errno));
        return 1;
    }
    unlink(keyring_dest);
    printf("Removed repository lumen-store-%s. Refreshing APT cache...\n", id);
    fflush(stdout);
    return run_apt_update(NULL);
}

// Do not verify one file and then pass a user-writable path to APT or
// GnuPG. Copy bounded regular files privately, then check the reviewed hash.
static int with_snapshot(char **args, bool package) {
    const char *path = args[package ? 2 : 6], *digest = args[package ? 3 : 7];
    if (*path != '/' || (package && (strlen(path) < 5 || strcmp(path + strlen(path)-4, ".deb")))) return 2;
    int in = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (in < 0) return stale();
    struct stat st;
    off_t limit = package ? MAX_DEB_BYTES : MAX_KEY_BYTES;
    if (fstat(in, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0 || st.st_size > limit) {
        close(in);
        return 2;
    }
    char dir[] = "/var/tmp/lumen-store.XXXXXX";
    if (!mkdtemp(dir)) { close(in); return 1; }
    char copy[PATH_MAX];
    snprintf(copy, sizeof(copy), "%s/%s", dir, package ? "package.deb" : "keyring");
    int out = open(copy, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    off_t remaining = st.st_size;
    char buffer[65536];
    while (out >= 0 && remaining > 0) {
        ssize_t n = read(in, buffer, remaining < (off_t)sizeof(buffer) ? (size_t)remaining : sizeof(buffer));
        if (n <= 0 || write(out, buffer, n) != n) break;
        remaining -= n;
    }
    close(in);
    int rc = STORE_STALE;
    if (out >= 0 && !close(out) && !remaining && matches_file(copy, digest))
        rc = package ? cmd_install_deb(copy, args[4])
                     : cmd_add_repo(args[2], args[3], args[4], args[5], copy);
    else rc = stale();
    unlink(copy);
    rmdir(dir);
    return rc;
}

struct fwupd_update_item {
    char device_id[65];
    char current_version[65];
    char target_version[65];
};

static const char *json_skip_ws(const char *p) {
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    return p;
}

static const char *json_read_string(const char *p, char *out, size_t out_cap) {
    p = json_skip_ws(p);
    if (*p != '"') return NULL;
    p++;
    size_t n = 0;
    while (*p && *p != '"') {
        unsigned char ch = (unsigned char)*p++;
        if (ch == '\\') {
            if (!*p) return NULL;
            char esc = *p++;
            switch (esc) {
                case '"': ch = '"'; break;
                case '\\': ch = '\\'; break;
                case '/': ch = '/'; break;
                case 'b': ch = '\b'; break;
                case 'f': ch = '\f'; break;
                case 'n': ch = '\n'; break;
                case 'r': ch = '\r'; break;
                case 't': ch = '\t'; break;
                case 'u': {
                    unsigned int code = 0;
                    for (int k = 0; k < 4; k++) {
                        if (!isxdigit((unsigned char)p[k])) return NULL;
                        code <<= 4;
                        if (p[k] >= '0' && p[k] <= '9') code |= (unsigned int)(p[k] - '0');
                        else if (p[k] >= 'a' && p[k] <= 'f') code |= (unsigned int)(p[k] - 'a' + 10);
                        else code |= (unsigned int)(p[k] - 'A' + 10);
                    }
                    p += 4;
                    ch = (code < 0x80) ? (unsigned char)code : '?';
                    break;
                }
                default: return NULL;
            }
        } else if (ch < 0x20) {
            return NULL;
        }
        if (out && n + 1 < out_cap) out[n++] = (char)ch;
    }
    if (*p != '"') return NULL;
    if (out && out_cap > 0) out[n] = '\0';
    return p + 1;
}

static const char *json_skip_value(const char *p, int depth) {
    if (depth > 32) return NULL;
    p = json_skip_ws(p);
    if (*p == '"') return json_read_string(p, NULL, 0);
    if (*p == '{') {
        p = json_skip_ws(p + 1);
        if (*p == '}') return p + 1;
        for (;;) {
            p = json_read_string(p, NULL, 0);
            if (!p) return NULL;
            p = json_skip_ws(p);
            if (*p != ':') return NULL;
            p = json_skip_value(p + 1, depth + 1);
            if (!p) return NULL;
            p = json_skip_ws(p);
            if (*p == ',') { p++; continue; }
            if (*p == '}') return p + 1;
            return NULL;
        }
    }
    if (*p == '[') {
        p = json_skip_ws(p + 1);
        if (*p == ']') return p + 1;
        for (;;) {
            p = json_skip_value(p, depth + 1);
            if (!p) return NULL;
            p = json_skip_ws(p);
            if (*p == ',') { p++; continue; }
            if (*p == ']') return p + 1;
            return NULL;
        }
    }
    if (!strncmp(p, "true", 4)) return p + 4;
    if (!strncmp(p, "false", 5)) return p + 5;
    if (!strncmp(p, "null", 4)) return p + 4;
    if (*p == '-' || isdigit((unsigned char)*p)) {
        if (*p == '-') p++;
        if (!isdigit((unsigned char)*p)) return NULL;
        while (isdigit((unsigned char)*p)) p++;
        if (*p == '.') {
            p++;
            if (!isdigit((unsigned char)*p)) return NULL;
            while (isdigit((unsigned char)*p)) p++;
        }
        if (*p == 'e' || *p == 'E') {
            p++;
            if (*p == '+' || *p == '-') p++;
            if (!isdigit((unsigned char)*p)) return NULL;
            while (isdigit((unsigned char)*p)) p++;
        }
        return p;
    }
    return NULL;
}

static const char *json_read_first_release_version(const char *p, char *ver_out, size_t ver_cap) {
    p = json_skip_ws(p);
    if (*p != '[') return json_skip_value(p, 2);
    p = json_skip_ws(p + 1);
    if (*p == ']') return p + 1;
    bool first = true;
    for (;;) {
        p = json_skip_ws(p);
        if (first && *p == '{') {
            p = json_skip_ws(p + 1);
            if (*p != '}') {
                for (;;) {
                    char key[64];
                    p = json_read_string(p, key, sizeof(key));
                    if (!p) return NULL;
                    p = json_skip_ws(p);
                    if (*p != ':') return NULL;
                    p = json_skip_ws(p + 1);
                    if (!strcmp(key, "Version") && *p == '"') {
                        p = json_read_string(p, ver_out, ver_cap);
                    } else {
                        p = json_skip_value(p, 3);
                    }
                    if (!p) return NULL;
                    p = json_skip_ws(p);
                    if (*p == ',') { p++; continue; }
                    if (*p == '}') break;
                    return NULL;
                }
            }
            p++;
        } else {
            p = json_skip_value(p, 2);
            if (!p) return NULL;
        }
        first = false;
        p = json_skip_ws(p);
        if (*p == ',') { p++; continue; }
        if (*p == ']') return p + 1;
        return NULL;
    }
}

static bool fwupd_parse_updates_json(const char *json, struct fwupd_update_item *items,
                                     size_t max_items, size_t *out_count) {
    if (!json || !items || !out_count) return false;
    *out_count = 0;
    const char *p = json_skip_ws(json);
    if (*p != '{') return false;
    p = json_skip_ws(p + 1);
    if (*p == '}') return true;
    for (;;) {
        char key[64];
        p = json_read_string(p, key, sizeof(key));
        if (!p) return false;
        p = json_skip_ws(p);
        if (*p != ':') return false;
        p = json_skip_ws(p + 1);
        if (!strcmp(key, "Devices") && *p == '[') {
            p = json_skip_ws(p + 1);
            if (*p != ']') {
                for (;;) {
                    p = json_skip_ws(p);
                    if (*p != '{') return false;
                    struct fwupd_update_item item;
                    memset(&item, 0, sizeof(item));
                    p = json_skip_ws(p + 1);
                    if (*p != '}') {
                        for (;;) {
                            char dkey[64];
                            p = json_read_string(p, dkey, sizeof(dkey));
                            if (!p) return false;
                            p = json_skip_ws(p);
                            if (*p != ':') return false;
                            p = json_skip_ws(p + 1);
                            if (!strcmp(dkey, "DeviceId") && *p == '"') {
                                p = json_read_string(p, item.device_id, sizeof(item.device_id));
                            } else if (!strcmp(dkey, "Version") && *p == '"') {
                                p = json_read_string(p, item.current_version, sizeof(item.current_version));
                            } else if (!strcmp(dkey, "Releases")) {
                                p = json_read_first_release_version(p, item.target_version, sizeof(item.target_version));
                            } else {
                                p = json_skip_value(p, 2);
                            }
                            if (!p) return false;
                            p = json_skip_ws(p);
                            if (*p == ',') { p++; continue; }
                            if (*p == '}') break;
                            return false;
                        }
                    }
                    p++;
                    if (valid_fwupd_device_id(item.device_id) &&
                        valid_fwupd_version(item.current_version) &&
                        valid_fwupd_version(item.target_version)) {
                        if (*out_count >= max_items) return false;
                        items[(*out_count)++] = item;
                    }
                    p = json_skip_ws(p);
                    if (*p == ',') { p++; continue; }
                    if (*p == ']') break;
                    return false;
                }
            }
            p++;
        } else {
            p = json_skip_value(p, 1);
            if (!p) return false;
        }
        p = json_skip_ws(p);
        if (*p == ',') { p++; continue; }
        if (*p == '}') return true;
        return false;
    }
}

static bool parse_fwupd_plan(const char *plan, struct fwupd_update_item *items,
                             size_t max_items, size_t *out_count) {
    if (!plan || !*plan || !items || !out_count) return false;
    *out_count = 0;
    const char *line = plan;
    while (*line) {
        const char *end = strchr(line, '\n');
        if (!end || strncmp(line, "Fwupd ", 6) != 0) return false;
        size_t len = (size_t)(end - (line + 6));
        if (len == 0 || len >= 256) return false;
        char buf[256];
        memcpy(buf, line + 6, len);
        buf[len] = '\0';
        char *sp1 = strchr(buf, ' ');
        if (!sp1) return false;
        *sp1++ = '\0';
        char *sp2 = strchr(sp1, ' ');
        if (!sp2 || strchr(sp2 + 1, ' ') != NULL) return false;
        *sp2++ = '\0';
        if (!valid_fwupd_device_id(buf) || !valid_fwupd_version(sp1) || !valid_fwupd_version(sp2)) return false;
        if (*out_count >= max_items) return false;
        for (size_t i = 0; i < *out_count; i++) {
            if (!strcmp(items[i].device_id, buf)) return false;
        }
        struct fwupd_update_item *it = &items[(*out_count)++];
        size_t l1 = strlen(buf), l2 = strlen(sp1), l3 = strlen(sp2);
        memcpy(it->device_id, buf, l1 + 1);
        memcpy(it->current_version, sp1, l2 + 1);
        memcpy(it->target_version, sp2, l3 + 1);
        line = end + 1;
    }
    return *out_count > 0;
}

static bool fwupd_items_contain(const struct fwupd_update_item *list, size_t count,
                                const struct fwupd_update_item *needle) {
    for (size_t i = 0; i < count; i++) {
        if (!strcmp(list[i].device_id, needle->device_id) &&
            !strcmp(list[i].current_version, needle->current_version) &&
            !strcmp(list[i].target_version, needle->target_version)) {
            return true;
        }
    }
    return false;
}

static bool fwupd_plan_matches_updates(const struct fwupd_update_item *live, size_t live_count,
                                       const struct fwupd_update_item *plan, size_t plan_count,
                                       bool exact_set) {
    if (plan_count == 0) return false;
    if (exact_set && live_count != plan_count) return false;
    for (size_t i = 0; i < plan_count; i++) {
        if (!fwupd_items_contain(live, live_count, &plan[i])) return false;
    }
    return true;
}

static bool query_live_fwupd_updates(struct fwupd_update_item *items, size_t max_items, size_t *out_count) {
    FILE *output = tmpfile();
    if (!output) return false;
    char *argv[] = {
        FWUPDMGR_PATH,
        "--json",
        "--no-unreported-check",
        "--no-metadata-check",
        "--no-remote-check",
        "get-updates",
        NULL
    };
    int rc = run_exec(FWUPDMGR_PATH, argv, fileno(output));
    if (rc != 0) {
        fclose(output);
        *out_count = 0;
        return rc == 2;
    }
    if (fseek(output, 0, SEEK_END) != 0) { fclose(output); return false; }
    long sz = ftell(output);
    if (sz < 0 || sz > MAX_FWUPD_JSON_BYTES) { fclose(output); return false; }
    rewind(output);
    char *buf = malloc((size_t)sz + 1);
    if (!buf) { fclose(output); return false; }
    size_t nread = fread(buf, 1, (size_t)sz, output);
    buf[nread] = '\0';
    fclose(output);
    bool ok = fwupd_parse_updates_json(buf, items, max_items, out_count);
    free(buf);
    return ok;
}

static int cmd_fwupd_refresh(void) {
    if (access(FWUPDMGR_PATH, X_OK) != 0) {
        fprintf(stderr, "fwupdmgr is not installed. Install the fwupd package first.\n");
        return 127;
    }
    emit_stage("committing");
    fprintf(stderr, "@@LUMEN_STORE:PROGRESS:0:0:Downloading signed LVFS firmware metadata...\n");
    fflush(stderr);
    char *argv[] = {
        FWUPDMGR_PATH,
        "--json",
        "--no-unreported-check",
        "--no-remote-check",
        "--no-reboot-check",
        "refresh",
        "--force",
        NULL
    };
    int rc = run_exec(FWUPDMGR_PATH, argv, -1);
    if (rc == 2) {
        printf("Firmware metadata is already up to date.\n");
        return 0;
    }
    return rc;
}

static int cmd_fwupd_update_one(const char *device_id, const char *current_ver, const char *target_ver) {
    if (!valid_fwupd_device_id(device_id) ||
        !valid_fwupd_version(current_ver) ||
        !valid_fwupd_version(target_ver)) {
        fprintf(stderr, "Invalid firmware update parameters.\n");
        return 2;
    }
    if (access(FWUPDMGR_PATH, X_OK) != 0) {
        fprintf(stderr, "fwupdmgr is not installed.\n");
        return 127;
    }
    struct fwupd_update_item live[MAX_FWUPD_DEVICES];
    size_t live_count = 0;
    struct fwupd_update_item expected;
    snprintf(expected.device_id, sizeof(expected.device_id), "%s", device_id);
    snprintf(expected.current_version, sizeof(expected.current_version), "%s", current_ver);
    snprintf(expected.target_version, sizeof(expected.target_version), "%s", target_ver);
    if (!query_live_fwupd_updates(live, MAX_FWUPD_DEVICES, &live_count) ||
        !fwupd_plan_matches_updates(live, live_count, &expected, 1, false)) {
        return stale();
    }
    emit_stage("committing");
    fprintf(stderr, "@@LUMEN_STORE:PROGRESS:0:1:Writing firmware %s (%s -> %s)\n",
            device_id, current_ver, target_ver);
    fflush(stderr);
    char *argv[] = {
        FWUPDMGR_PATH,
        "-y",
        "--no-reboot-check",
        "--no-unreported-check",
        "--no-metadata-check",
        "--no-remote-check",
        "update",
        (char *)device_id,
        NULL
    };
    return run_exec(FWUPDMGR_PATH, argv, -1);
}

static int cmd_fwupd_update_all(const char *plan) {
    struct fwupd_update_item planned[MAX_FWUPD_DEVICES];
    size_t planned_count = 0;
    if (!parse_fwupd_plan(plan, planned, MAX_FWUPD_DEVICES, &planned_count)) {
        fprintf(stderr, "Invalid firmware update plan.\n");
        return 2;
    }
    if (access(FWUPDMGR_PATH, X_OK) != 0) {
        fprintf(stderr, "fwupdmgr is not installed.\n");
        return 127;
    }
    struct fwupd_update_item live[MAX_FWUPD_DEVICES];
    size_t live_count = 0;
    if (!query_live_fwupd_updates(live, MAX_FWUPD_DEVICES, &live_count) ||
        !fwupd_plan_matches_updates(live, MAX_FWUPD_DEVICES < live_count ? MAX_FWUPD_DEVICES : live_count, planned, planned_count, true)) {
        return stale();
    }
    emit_stage("committing");
    size_t succeeded = 0;
    int first_error = 0;
    for (size_t i = 0; i < planned_count; i++) {
        fprintf(stderr, "@@LUMEN_STORE:PROGRESS:%zu:%zu:Updating device %zu of %zu (%s -> %s)\n",
                i, planned_count, i + 1, planned_count,
                planned[i].current_version, planned[i].target_version);
        fflush(stderr);
        char *argv[] = {
            FWUPDMGR_PATH,
            "-y",
            "--no-reboot-check",
            "--no-unreported-check",
            "--no-metadata-check",
            "--no-remote-check",
            "update",
            planned[i].device_id,
            NULL
        };
        int rc = run_exec(FWUPDMGR_PATH, argv, -1);
        if (rc == 0) {
            succeeded++;
            printf("Updated firmware %s (%s -> %s)\n",
                   planned[i].device_id, planned[i].current_version, planned[i].target_version);
        } else {
            if (!first_error) first_error = rc;
            fprintf(stderr, "Failed firmware %s (%s -> %s): exit %d\n",
                    planned[i].device_id, planned[i].current_version, planned[i].target_version, rc);
        }
        fflush(stdout);
    }
    printf("Applied %zu of %zu reviewed firmware updates.\n", succeeded, planned_count);
    return first_error;
}

// One polkit action per class. pkexec chooses the action from this path and
// the first argument (org.freedesktop.policykit.exec.argv1), so the class is
// what decides whether a password is asked and whether it is remembered. A
// command runs only under its own class. Without that, "catalog install-pkg"
// would install with the authorization meant for reading package lists.
static const struct { const char *class, *command; int argc; } COMMANDS[] = {
    { "catalog", "refresh", 3 },
    { "packages", "install-pkg", 0 },
    { "packages", "remove-pkg", 0 },
    { "packages", "upgrade-pkg", 0 },
    { "packages", "upgrade-all", 4 },
    { "packages", "finish", 3 },
    { "packages", "repair", 4 },
    { "firmware", "fwupd-refresh", 3 },
    { "firmware", "fwupd-update", 6 },
    { "firmware", "fwupd-update-all", 4 },
    { "sources", "install-deb", 6 },
    { "sources", "add-repo", 9 },
    { "sources", "remove-repo", 5 },
};

static bool command_in_class(int argc, char **argv) {
    if (argc < 3) return false;
    for (size_t i = 0; i < sizeof(COMMANDS) / sizeof(*COMMANDS); i++)
        if (!strcmp(argv[1], COMMANDS[i].class) && !strcmp(argv[2], COMMANDS[i].command)) {
            if (COMMANDS[i].argc) return argc == COMMANDS[i].argc;
            // Named packages only. One or more distinct names, then one digest.
            if (argc < 5 || argc > 4 + STORE_BATCH_LIMIT) return false;
            for (int t = 3; t < argc - 1; t++) {
                if (!valid_pkg_name(argv[t])) return false;
                for (int j = 3; j < t; j++) if (!strcmp(argv[t], argv[j])) return false;
            }
            return true;
        }
    return false;
}

// Who asked. pkexec and sudo each name the requesting account in a variable
// that only root can have set here, because this program refuses to run unless
// its real UID is 0 too. The answer goes to the audit log and to Store's
// Activity. No check is skipped or relaxed because of it.
struct caller {
    const char *route;
    long uid;
};

static bool parse_uid(const char *text, long *uid) {
    if (!text || !isdigit((unsigned char)*text)) return false;
    char *end = NULL;
    errno = 0;
    long value = strtol(text, &end, 10);
    if (errno || *end || value < 0 || value >= (long)UINT_MAX) return false;
    *uid = value;
    return true;
}

static struct caller identify_caller(void) {
    struct caller who = { "root", 0 };
    if (geteuid() != 0 || getuid() != 0) {
        who.route = "none";
        who.uid = (long)getuid();
    } else if (parse_uid(getenv("PKEXEC_UID"), &who.uid)) {
        who.route = "polkit";
    } else if (parse_uid(getenv("SUDO_UID"), &who.uid)) {
        who.route = "sudo";
    }
    return who;
}

static int run_command(int argc, char **argv) {
    const char *cmd = argv[1];
    if (strcmp(cmd, "refresh") == 0 && argc == 2) {
        return run_apt_update(NULL);
    }
    if ((strcmp(cmd, "install-pkg") == 0 ||
         strcmp(cmd, "remove-pkg") == 0 ||
         strcmp(cmd, "upgrade-pkg") == 0) && argc >= 4) {
        // command_in_class checked all names and bounded their count.
        const char *digest = argv[argc - 1];
        argv[argc - 1] = NULL;
        return apply_plan(cmd, argv + 2, digest);
    }
    if ((strcmp(cmd, "upgrade-all") == 0 || strcmp(cmd, "repair") == 0) && argc == 3) {
        return apply_plan(cmd, NULL, argv[2]);
    }
    // No argument: nothing the requester says decides what is set up.
    if (strcmp(cmd, "finish") == 0 && argc == 2) {
        return apply_plan(cmd, NULL, NULL);
    }
    if (strcmp(cmd, "install-deb") == 0 && argc == 5) {
        return with_snapshot(argv, true);
    }
    if (strcmp(cmd, "add-repo") == 0 && argc == 8) {
        return with_snapshot(argv, false);
    }
    if (strcmp(cmd, "remove-repo") == 0 && argc == 4) {
        return cmd_remove_repo(argv[2], argv[3]);
    }
    if (strcmp(cmd, "fwupd-refresh") == 0 && argc == 2) {
        return cmd_fwupd_refresh();
    }
    if (strcmp(cmd, "fwupd-update") == 0 && argc == 5) {
        return cmd_fwupd_update_one(argv[2], argv[3], argv[4]);
    }
    if (strcmp(cmd, "fwupd-update-all") == 0 && argc == 3) {
        return cmd_fwupd_update_all(argv[2]);
    }
    return 2;
}

// The requester's two files, standard output and standard error, are its
// own: it may stop reading them, close them or end, at any moment. Whatever
// writes to them then waits for as long as the requester likes, or is ended
// by SIGPIPE: APT with the lists' lock held, dpkg between two packages, or
// the process that reads dpkg's progress, after which dpkg ends on its next
// line. So nothing that does the work writes to them. The work is done by a
// second process, and it and everything it starts write to two pipes that
// belong to this one, which stays behind and passes on what they say:
// - A requester that takes nothing for STORE_LISTEN_LIMIT seconds, or whose
//   file is closed, is no longer heard on that file. What the run says after
//   that is read and dropped, so the run never waits for its requester again.
// - This process ignores SIGPIPE. It has no lock and changes nothing.
// - It never changes how the requester's files behave (O_NONBLOCK belongs to
//   the open file, which the requester shares).
// - It ends when the work has ended and says how. A program a package script
//   left running with the pipes open does not keep it.
// - A signal that asks this process to end is handed to the one that does
//   the work, which it ends as it ended the whole helper before: sudo passes
//   such a signal on, and Store sends one to a question that takes too long.
// The requester's line for a cancel is standard input and stays with the
// process that does the work.
static pid_t worker;

static void tick(int sig) { (void)sig; }

static void hand_on(int sig) {
    if (worker > 0) kill(worker, sig);
}

static bool pass_on(int to, const char *data, size_t length) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    time_t until = now.tv_sec + STORE_LISTEN_LIMIT;
    while (length > 0) {
        clock_gettime(CLOCK_MONOTONIC, &now);
        if (now.tv_sec >= until) return false;
        struct pollfd ready = { .fd = to, .events = POLLOUT };
        int pr = poll(&ready, 1, 1000);
        if (pr < 0 && errno != EINTR) return false;
        if (pr <= 0) continue;
        if (ready.revents & (POLLERR | POLLNVAL)) return false;
        // A file that said it was ready and then takes nothing: the timer interrupts the write.
        ssize_t wrote = write(to, data, length);
        if (wrote < 0 && errno != EINTR && errno != EAGAIN) return false;
        if (wrote > 0) {
            data += wrote;
            length -= (size_t)wrote;
        }
    }
    return true;
}

// Returns in the process that does the work with -1, and in the one that
// stays behind with the status the work ended with.
static int work_behind_a_relay(void) {
    int said[2][2];
    if (pipe2(said[0], O_CLOEXEC) != 0) return 127;
    if (pipe2(said[1], O_CLOEXEC) != 0) return 127;
    fflush(NULL);
    worker = fork();
    if (worker < 0) {
        perror("fork");
        return 127;
    }
    if (worker == 0) {
        if (dup2(said[0][1], STDOUT_FILENO) < 0 || dup2(said[1][1], STDERR_FILENO) < 0) _exit(126);
        for (int i = 0; i < 2; i++) {
            close(said[i][0]);
            close(said[i][1]);
        }
        return -1;
    }
    redirect_stdin_devnull();
    signal(SIGPIPE, SIG_IGN);
    static const int ending[] = { SIGTERM, SIGINT, SIGHUP, SIGQUIT };
    struct sigaction handed = { .sa_handler = hand_on }, every = { .sa_handler = tick };
    sigemptyset(&handed.sa_mask);
    sigemptyset(&every.sa_mask);
    for (size_t i = 0; i < sizeof(ending) / sizeof(*ending); i++) sigaction(ending[i], &handed, NULL);
    // Once a second, so that no write to the requester waits unseen.
    sigaction(SIGALRM, &every, NULL);
    struct itimerval second = { { 1, 0 }, { 1, 0 } };
    setitimer(ITIMER_REAL, &second, NULL);
    struct {
        int from, to;
        bool heard;
    } file[2] = { { said[0][0], STDOUT_FILENO, true }, { said[1][0], STDERR_FILENO, true } };
    close(said[0][1]);
    close(said[1][1]);
    int status = 0;
    bool ended = false;
    while (file[0].from >= 0 || file[1].from >= 0) {
        if (!ended) {
            pid_t found = waitpid(worker, &status, WNOHANG);
            ended = found == worker || (found < 0 && errno != EINTR);
            if (found < 0 && errno != EINTR) status = 127 << 8;
        }
        struct pollfd waiting[2] = { { file[0].from, POLLIN, 0 }, { file[1].from, POLLIN, 0 } };
        int pr = poll(waiting, 2, ended ? 0 : 1000);
        if (pr < 0 && errno != EINTR) break;
        if (pr == 0 && ended) break;
        for (int i = 0; pr > 0 && i < 2; i++) {
            if (!waiting[i].revents) continue;
            char chunk[4096];
            ssize_t n = read(file[i].from, chunk, sizeof(chunk));
            if (n > 0) {
                if (file[i].heard && !pass_on(file[i].to, chunk, (size_t)n)) file[i].heard = false;
            } else if (n == 0 || errno != EINTR) {
                close(file[i].from);
                file[i].from = -1;
            }
        }
    }
    if (!ended) {
        while (waitpid(worker, &status, 0) < 0)
            if (errno != EINTR) return 127;
    }
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) {
        syslog(LOG_WARNING, "the run was ended by signal %d", WTERMSIG(status));
        return 128 + WTERMSIG(status);
    }
    return 1;
}

int main(int argc, char **argv) {
    inherit_nothing();
    ensure_standard_fds();
    if (argc < 2) {
        fprintf(stderr, "Usage: lumen-store-helper check-policy | <catalog|packages|firmware|sources> <command> ...\n");
        return 2;
    }
    struct caller who = identify_caller();
    if (strcmp(argv[1], "check-policy") == 0) {
        printf("OK uid=%ld euid=%ld file_repos=%d caller=%s:%ld\n",
               (long)getuid(), (long)geteuid(), file_repos_permitted() ? 1 : 0, who.route, who.uid);
        return 0;
    }
    // The real UID must be root as well. If this file were ever installed
    // setuid, an ordinary account could otherwise reach it with an
    // environment of its own choosing.
    if (geteuid() != 0 || getuid() != 0) {
        fprintf(stderr, "lumen-store-helper needs administrator privileges through polkit (pkexec) or sudo.\n");
        return 126;
    }
    if (!command_in_class(argc, argv)) {
        fprintf(stderr, "Invalid subcommand, class or argument count for lumen-store-helper.\n");
        return 2;
    }
    // pkexec keeps the caller's file mode mask and sudo keeps its directory.
    // Package scripts and the files written here must not inherit either.
    umask(022);
    if (chdir("/") != 0) return 126;

    // Package names are checked before use and are the only argument logged.
    // Update All and a repair name none: their third argument is the reviewed
    // plan's digest. Finishing has no third argument.
    bool named = !strcmp(argv[2], "install-pkg") || !strcmp(argv[2], "upgrade-pkg") || !strcmp(argv[2], "remove-pkg");
    // command_in_class bounded and validated each name. Include all names
    // of a shared run, leaving the trailing digest out of both audit lines.
    char subject[STORE_BATCH_LIMIT * (128 + 1) + 1] = "";
    if (named) {
        size_t used = 0;
        for (int i = 3; i < argc - 1; i++) {
            size_t length = strlen(argv[i]);
            if (length + 1 >= sizeof(subject) - used) return 2;
            subject[used++] = ' ';
            memcpy(subject + used, argv[i], length);
            used += length;
        }
    }
    openlog("lumen-store-helper", LOG_PID, LOG_AUTHPRIV);
    syslog(LOG_NOTICE, "uid %ld through %s: %s %s%s", who.uid, who.route, argv[1], argv[2], subject);
    int ended = work_behind_a_relay();
    if (ended >= 0) return ended;
    fprintf(stderr, "@@LUMEN_STORE:CALLER:%s:%ld\n", who.route, who.uid);
    // A pipe as standard input is the requester's cancel line. Say so, so that
    // Store offers Cancel only where the helper is listening.
    struct stat input;
    if (fstat(STDIN_FILENO, &input) == 0 && S_ISFIFO(input.st_mode)) {
        cancel_fd = STDIN_FILENO;
        fprintf(stderr, "@@LUMEN_STORE:CANCEL:listening\n");
    }
    emit_stage("verifying");
    int rc = run_command(argc - 1, argv + 1);
    syslog(rc ? LOG_WARNING : LOG_NOTICE, "uid %ld through %s: %s %s%s ended with status %d",
           who.uid, who.route, argv[1], argv[2], subject, rc);
    closelog();
    return rc;
}
