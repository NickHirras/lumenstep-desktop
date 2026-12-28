// SPDX-License-Identifier: GPL-2.0-or-later
// Scoped privileged helper for the battery charge limit and for how long the
// computer stays suspended before it hibernates. Invoked via pkexec (Polkit).
// It accepts only fixed values, never a path or a device name.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define SYSFS_ROOT "/sys/class/power_supply"
#define UDEV_DIR "/etc/udev/rules.d"
#define RULES_NAME "90-lumenstep-charge-limit.rules"
#define SYSTEMD_DIR "/etc/systemd"
#define SLEEP_NAME "60-lumenstep-hibernate.conf"
#define SYSTEMCTL "/usr/bin/systemctl"
#define DMI_DIR "/sys/class/dmi/id"
#define POWER_DIR "/sys/power"

enum { EXIT_FAILED = 1, EXIT_USAGE = 2, EXIT_UNSUPPORTED = 3, EXIT_DENIED = 126 };

// The start threshold must stay below the end threshold, or drivers such as
// thinkpad_acpi reject the write. Lower it first, and only when needed. Battery
// drivers can add these attributes after the battery appears and then announce
// a change, so match both events and write only when the value differs.
#define RULE_MATCH "ACTION==\"add|change\", SUBSYSTEM==\"power_supply\", KERNEL==\"BAT*\", "
static const char RULES[] =
    "# Written by lumen-power-helper. Set the charge limit to 100% to remove it.\n"
    RULE_MATCH "TEST==\"charge_control_end_threshold\", "
    "ATTR{charge_control_start_threshold}==\"8?|9?|100\", ATTR{charge_control_start_threshold}=\"75\"\n"
    RULE_MATCH "TEST==\"charge_control_end_threshold\", "
    "ATTR{charge_control_end_threshold}!=\"80\", ATTR{charge_control_end_threshold}=\"80\"\n"
    RULE_MATCH "TEST!=\"charge_control_end_threshold\", TEST==\"charge_stop_threshold\", "
    "ATTR{charge_start_threshold}==\"8?|9?|100\", ATTR{charge_start_threshold}=\"75\"\n"
    RULE_MATCH "TEST!=\"charge_control_end_threshold\", TEST==\"charge_stop_threshold\", "
    "ATTR{charge_stop_threshold}!=\"80\", ATTR{charge_stop_threshold}=\"80\"\n";

// Only the lid needs logind's own setting. The desktop reads the sleep file and
// asks for the matching kind of sleep itself.
static const char LID[] =
    "# Written by lumen-power-helper. Set Hibernate after to Never to remove it.\n"
    "[Login]\nHandleLidSwitch=suspend-then-hibernate\n";

static void ensure_standard_fds(void) {
    for (int fd = 0; fd <= 2; fd++) {
        if (fcntl(fd, F_GETFD) < 0 && errno == EBADF) {
            int null_fd = open("/dev/null", fd == 0 ? O_RDONLY : O_WRONLY);
            if (null_fd < 0) _exit(EXIT_DENIED);
            if (null_fd != fd) {
                if (dup2(null_fd, fd) < 0) _exit(EXIT_DENIED);
                close(null_fd);
            }
        }
    }
}

// Unit tests run without any privilege. The environment has no influence once
// the process is root or set-user-ID.
static bool unprivileged_test(void) {
    if (geteuid() == 0 || geteuid() != getuid()) return false;
    const char *flag = getenv("LUMEN_POWER_HELPER_TEST");
    return flag && strcmp(flag, "1") == 0;
}

static const char *test_path(bool test, const char *name, const char *fallback) {
    const char *value = test ? getenv(name) : NULL;
    return value && *value ? value : fallback;
}

static bool write_all(int fd, const char *text) {
    size_t length = strlen(text);
    while (length) {
        ssize_t written = write(fd, text, length);
        if (written < 0 && errno == EINTR) continue;
        if (written <= 0) return false;
        text += written;
        length -= (size_t)written;
    }
    return true;
}

static bool read_attr(int dir, const char *name, char *out, size_t size) {
    int fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return false;
    ssize_t count;
    do count = read(fd, out, size - 1); while (count < 0 && errno == EINTR);
    close(fd);
    if (count < 0) return false;
    while (count > 0 && strchr(" \t\r\n", out[count - 1])) count--;
    out[count] = '\0';
    return true;
}

static bool read_percent(int dir, const char *name, long *value) {
    char text[32], *end;
    if (!read_attr(dir, name, text, sizeof text) || !*text) return false;
    errno = 0;
    *value = strtol(text, &end, 10);
    return !errno && !*end;
}

static int open_attr(int dir, const char *name) {
    return openat(dir, name, O_WRONLY | O_NOFOLLOW | O_CLOEXEC);
}

// Sysfs reports a rejected value from write itself.
static bool write_attr(int dir, const char *name, const char *text) {
    int fd = open_attr(dir, name);
    if (fd < 0) return false;
    bool ok = write_all(fd, text);
    int saved = errno;
    close(fd);
    errno = saved;
    return ok;
}

static bool is_system_battery(int dir) {
    char text[32];
    if (!read_attr(dir, "type", text, sizeof text) || strcmp(text, "Battery")) return false;
    // Device scope marks mice, headsets and other peripherals.
    return !read_attr(dir, "scope", text, sizeof text) || strcmp(text, "Device");
}

static bool set_limit(int dir, const char *battery, int limit) {
    static const struct { const char *end, *start; } names[] = {
        {"charge_control_end_threshold", "charge_control_start_threshold"},
        {"charge_stop_threshold", "charge_start_threshold"},
    };
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
        int fd = open_attr(dir, names[i].end);
        if (fd < 0) continue;
        long start = -1;
        bool has_start = read_percent(dir, names[i].start, &start);
        // If lowering the start fails, the driver decides on the end write.
        if (limit == 80 && has_start && start >= 80) write_attr(dir, names[i].start, "75\n");
        bool ok = write_all(fd, limit == 80 ? "80\n" : "100\n");
        if (!ok) fprintf(stderr, "Cannot set %s on %s: %s\n", names[i].end, battery, strerror(errno));
        close(fd);
        if (ok && limit == 100 && has_start && start == 75 &&
            !write_attr(dir, names[i].start, "95\n")) {
            write_attr(dir, names[i].start, "0\n");
        }
        return ok;
    }
    return false;
}

static int apply_limit(const char *root, int limit) {
    DIR *supplies = opendir(root);
    if (!supplies) {
        fprintf(stderr, "Cannot read %s: %s\n", root, strerror(errno));
        return 0;
    }
    int applied = 0;
    struct dirent *entry;
    while ((entry = readdir(supplies))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        // Entries in /sys/class are links to the devices, so follow this one.
        int dir = openat(dirfd(supplies), entry->d_name, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (dir < 0) continue;
        if (is_system_battery(dir) && set_limit(dir, entry->d_name, limit)) applied++;
        close(dir);
    }
    closedir(supplies);
    return applied;
}

static bool sync_dir(const char *path) {
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return false;
    bool ok = fsync(fd) == 0;
    close(fd);
    return ok;
}

// Replace DIRECTORY/NAME with TEXT, or remove it when TEXT is NULL.
static bool persist(const char *directory, const char *name, const char *text) {
    char target[PATH_MAX], temporary[PATH_MAX];
    int a = snprintf(target, sizeof target, "%s/%s", directory, name);
    int b = snprintf(temporary, sizeof temporary, "%s/.%s.XXXXXX", directory, name);
    if (a < 0 || b < 0 || (size_t)a >= sizeof target || (size_t)b >= sizeof temporary) {
        errno = ENAMETOOLONG;
        return false;
    }
    if (!text) {
        if (unlink(target) == 0) return sync_dir(directory);
        return errno == ENOENT;
    }
    int fd = mkostemp(temporary, O_CLOEXEC);
    if (fd < 0) return false;
    bool ok = write_all(fd, text) && fchmod(fd, 0644) == 0 && fsync(fd) == 0;
    int saved = errno;
    if (close(fd) != 0 && ok) {
        ok = false;
        saved = errno;
    }
    if (ok && rename(temporary, target) == 0) return sync_dir(directory);
    if (ok) saved = errno;
    unlink(temporary);
    errno = saved;
    return false;
}

static bool reload_logind(const char *systemctl) {
    pid_t child = fork();
    if (child < 0) return false;
    if (child == 0) {
        char *const environment[] = {"PATH=/usr/bin:/bin", NULL};
        execle(systemctl, systemctl, "reload", "systemd-logind.service", (char *)NULL, environment);
        _exit(127);
    }
    int status;
    while (waitpid(child, &status, 0) < 0) {
        if (errno != EINTR) return false;
    }
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

// The clock does not wake a Chromebook from s2idle, so it would hibernate only
// once someone opens it. It does from S3, where the firmware offers that.
static bool needs_deep(const char *dmi, int power) {
    char text[64];
    int dir = open(dmi, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dir < 0) return false;
    bool google = read_attr(dir, "sys_vendor", text, sizeof text) && !strcmp(text, "Google");
    close(dir);
    return google && read_attr(power, "mem_sleep", text, sizeof text) && strstr(text, "s2idle") &&
           strstr(text, "deep");
}

// Zero minutes means Never: the computer then stays suspended, as systemd does by default.
static int hibernate_after(const char *root, const char *systemctl, const char *dmi, const char *power_dir,
                           int minutes) {
    char sleep_dir[PATH_MAX], login_dir[PATH_MAX], text[256];
    int a = snprintf(sleep_dir, sizeof sleep_dir, "%s/sleep.conf.d", root);
    int b = snprintf(login_dir, sizeof login_dir, "%s/logind.conf.d", root);
    if (a < 0 || b < 0 || (size_t)a >= sizeof sleep_dir || (size_t)b >= sizeof login_dir) return EXIT_FAILED;
    int power = open(power_dir, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    bool deep = power >= 0 && needs_deep(dmi, power);
    snprintf(text, sizeof text,
             "# Written by lumen-power-helper. Set Hibernate after to Never to remove it.\n"
             "[Sleep]\nHibernateDelaySec=%dmin\nHibernateOnACPower=no\n%s", minutes, deep ? "MemorySleepMode=deep\n" : "");
    if (minutes && ((mkdir(sleep_dir, 0755) != 0 && errno != EEXIST) ||
                    (mkdir(login_dir, 0755) != 0 && errno != EEXIST))) {
        fprintf(stderr, "Cannot create a directory in %s: %s\n", root, strerror(errno));
        return EXIT_FAILED;
    }
    if (!persist(login_dir, SLEEP_NAME, minutes ? LID : NULL) ||
        !persist(sleep_dir, SLEEP_NAME, minutes ? text : NULL)) {
        fprintf(stderr, "Cannot update %s in %s: %s\n", SLEEP_NAME, root, strerror(errno));
        return EXIT_FAILED;
    }
    // systemd leaves the last mode it used in place until a restart.
    if (deep && !minutes) write_attr(power, "mem_sleep", "s2idle\n");
    if (power >= 0) close(power);
    // The files hold from the next start in any case.
    if (!reload_logind(systemctl))
        fprintf(stderr, "Cannot reload systemd-logind. The lid follows this after a restart.\n");
    return 0;
}

// The minutes for one of the offered delays, or -1.
static int parse_delay(const char *text) {
    static const int delays[] = {0, 30, 60, 120, 240};
    for (size_t i = 0; i < sizeof delays / sizeof *delays; i++) {
        char name[8];
        snprintf(name, sizeof name, "%d", delays[i]);
        if (!strcmp(text, name)) return delays[i];
    }
    return -1;
}

int main(int argc, char **argv) {
    ensure_standard_fds();
    umask(022);
    int limit = 0, delay = -1;
    if (argc == 3 && !strcmp(argv[1], "charge-limit")) {
        if (!strcmp(argv[2], "80")) limit = 80;
        if (!strcmp(argv[2], "100")) limit = 100;
    }
    if (argc == 3 && !strcmp(argv[1], "hibernate-after")) delay = parse_delay(argv[2]);
    if (!limit && delay < 0) {
        fprintf(stderr, "Usage: lumen-power-helper charge-limit <80|100>\n"
                        "       lumen-power-helper hibernate-after <0|30|60|120|240>\n");
        return EXIT_USAGE;
    }
    bool test = unprivileged_test();
    if (geteuid() != 0 && !test) {
        fprintf(stderr, "lumen-power-helper requires administrator privileges via Polkit (pkexec).\n");
        return EXIT_DENIED;
    }
    if (delay >= 0)
        return hibernate_after(test_path(test, "LUMEN_POWER_SYSTEMD_DIR", SYSTEMD_DIR),
                               test_path(test, "LUMEN_POWER_SYSTEMCTL", SYSTEMCTL),
                               test_path(test, "LUMEN_POWER_DMI_DIR", DMI_DIR),
                               test_path(test, "LUMEN_POWER_POWER_DIR", POWER_DIR), delay);
    if (!apply_limit(test_path(test, "LUMEN_POWER_SYSFS_ROOT", SYSFS_ROOT), limit)) {
        fprintf(stderr, "No system battery on this computer accepts a charge limit.\n");
        return EXIT_UNSUPPORTED;
    }
    const char *rules = test_path(test, "LUMEN_POWER_UDEV_DIR", UDEV_DIR);
    if (access(rules, F_OK) != 0 && errno == ENOENT) {
        // Without udev rules, the limit holds until the firmware resets it.
        fprintf(stderr, "%s is missing. The charge limit may reset after a restart.\n", rules);
        return 0;
    }
    if (!persist(rules, RULES_NAME, limit == 80 ? RULES : NULL)) {
        fprintf(stderr, "Cannot update %s/%s: %s\n", rules, RULES_NAME, strerror(errno));
        return EXIT_FAILED;
    }
    return 0;
}
