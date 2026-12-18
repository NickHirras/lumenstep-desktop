// SPDX-License-Identifier: GPL-2.0-or-later
// Scoped privileged helper for LumenStore APT package and repository changes.
// Invoked via pkexec (Polkit) on a desktop session, or directly only as UID 0
// inside a disposable test container. Never uses a shell or allows unsigned repos.
#define _GNU_SOURCE
#include <ctype.h>
#include "StorePlan.h"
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

#define KEYRING_DIR "/etc/apt/keyrings"
#define SOURCES_DIR "/etc/apt/sources.list.d"
#define ALLOW_FILE_REPOS_MARKER "/etc/lumen-store/allow-file-repos"
#define MAX_DEB_BYTES (512LL * 1024LL * 1024LL)
#define MAX_KEY_BYTES (1024LL * 1024LL)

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

static int run_exec(const char *path, char *const argv[], int stdout_fd) {
    pid_t pid = fork();
    if (pid < 0) {
        perror("fork");
        return 127;
    }
    if (pid == 0) {
        if (stdout_fd >= 0) {
            if (dup2(stdout_fd, STDOUT_FILENO) < 0) _exit(126);
            close(stdout_fd);
        }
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
    if (pipe(pipefd) != 0) return false;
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
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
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

static int run_apt_update(void) {
    char *argv[] = {
        "/usr/bin/apt-get",
        "-o", "Acquire::AllowInsecureRepositories=false",
        "-o", "Acquire::AllowDowngradeToInsecureRepositories=false",
        "-o", "APT::Get::AllowUnauthenticated=false",
        "-o", "APT::Update::Error-Mode=any",
        "update",
        NULL
    };
    return run_exec("/usr/bin/apt-get", argv, -1);
}

// Compare under the helper's clean environment after authentication. Only
// fixed commands reach execve. The supplied records are data, never options.
static bool matches_review(char *const argv[], const char *review, bool digest) {
    if (!review || !*review || strlen(review) > STORE_PLAN_LIMIT) return false;
    FILE *output = tmpfile();
    if (!output) return false;
    int rc = run_exec(argv[0], argv, fileno(output));
    rewind(output);
    char *line = NULL;
    size_t capacity = 0;
    bool matched = false;
    while (!rc && getline(&line, &capacity, output) >= 0) {
        if (digest) {
            matched = strlen(review) == 64 && !strncmp(line, review, 64);
            break;
        }
        if (!store_plan_record(line)) continue;
        size_t length = strlen(line);
        if (strncmp(review, line, length)) break;
        review += length;
    }
    if (!digest) matched = !rc && !*review && feof(output) && !ferror(output);
    free(line);
    fclose(output);
    return matched;
}

static bool matches_file(char *path, const char *digest) {
    char *args[] = { "/usr/bin/sha256sum", "--", path, NULL };
    return matches_review(args, digest, true);
}

static int stale(void) {
    fprintf(stderr, "The reviewed input or APT plan changed or cannot be verified. Review again.\n");
    return STORE_STALE;
}

// Constrain the real invocation as well as the final simulation. APT takes
// its own lock only when applying, so another writer can still race the two.
struct package_args {
    char pinned[PATH_MAX];
    char *argv[16];
};

static bool package_arguments(struct package_args *out, const char *action, const char *target,
                              const char *plan) {
    if (!plan || !*plan || strlen(plan) > STORE_PLAN_LIMIT) return false;
    bool remove = !strcmp(action, "remove-pkg"), local = !strcmp(action, "install-deb");
    bool found = false, removals = false;
    size_t size = strlen(target);
    for (const char *line = plan; *line; ) {
        const char *end = strchr(line, '\n');
        if (!end || !store_plan_record(line)) return false;
        bool deleting = !strncmp(line, "Remv ", 5) || !strncmp(line, "Purg ", 5);
        removals |= deleting;
        if (!local && (remove ? deleting : !strncmp(line, "Inst ", 5)) &&
            !strncmp(line+5, target, size) && line[5+size]==' ') {
            if (found) return false;
            found = true;
            if (!remove) {
                const char *start = memchr(line, '(', end-line);
                if (!start) return false;
                start++;
                size_t n = strcspn(start, " )\n");
                if (!n || size+1+n >= sizeof(out->pinned)) return false;
                for (size_t i=0; i<n; i++)
                    if (!isalnum((unsigned char)start[i]) && !strchr(".+-:~", start[i])) return false;
                snprintf(out->pinned, sizeof(out->pinned), "%s=%.*s", target, (int)n, start);
            }
        }
        line = end+1;
    }
    if (!local && !found) return false;
    char *base[] = {
        "/usr/bin/apt-get", "-s", "--no-show-upgraded",
        "-o", "APT::Get::AllowUnauthenticated=false",
        "-o", "Acquire::AllowInsecureRepositories=false",
        "-o", "Acquire::AllowDowngradeToInsecureRepositories=false"
    };
    memcpy(out->argv, base, sizeof(base));
    size_t i = sizeof(base)/sizeof(*base);
    if (!removals) out->argv[i++] = "--no-remove";
    if (!strcmp(action, "upgrade-pkg")) out->argv[i++] = "--only-upgrade";
    out->argv[i++] = remove ? "remove" : "install";
    out->argv[i++] = "--";
    out->argv[i++] = local || remove ? (char *)target : out->pinned;
    out->argv[i] = NULL;
    return true;
}

static int apply_plan(const char *action, const char *target, const char *plan) {
    struct package_args args;
    if (!package_arguments(&args, action, target, plan) ||
        !matches_review(args.argv, plan, false)) return stale();
    args.argv[1] = "-y";
    return run_exec(args.argv[0], args.argv, -1);
}

static int cmd_install_deb(const char *raw_path, const char *plan) {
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
    return apply_plan("install-deb", resolved, plan);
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
    int sw = snprintf(sources_tmp, sizeof(sources_tmp), "%s.tmp.%ld", sources_dest, (long)getpid());
    if (sw < 0 || (size_t)sw >= sizeof(sources_tmp)) return 1;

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
    int rc = run_apt_update();
    if (rc != 0) {
        fprintf(stderr, "Repository verification failed (rolling back %s).\n", id);
        unlink(sources_dest);
        unlink(keyring_dest);
        return rc;
    }
    printf("Added verified repository lumen-store-%s.\n", id);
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
    if (unlink(sources_dest) != 0) {
        fprintf(stderr, "Store-managed repository '%s' not found: %s\n", id, strerror(errno));
        return 1;
    }
    unlink(keyring_dest);
    printf("Removed repository lumen-store-%s. Refreshing APT cache...\n", id);
    fflush(stdout);
    return run_apt_update();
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

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "Usage: lumen-store-helper <check-policy|refresh|install-pkg|remove-pkg|upgrade-pkg|install-deb|add-repo|remove-repo> ...\n");
        return 2;
    }
    const char *cmd = argv[1];
    if (strcmp(cmd, "check-policy") == 0) {
        printf("OK uid=%ld euid=%ld file_repos=%d\n",
               (long)getuid(), (long)geteuid(), file_repos_permitted() ? 1 : 0);
        return 0;
    }
    if (geteuid() != 0) {
        fprintf(stderr, "lumen-store-helper requires administrator privileges via Polkit (pkexec).\n");
        return 126;
    }
    if (strcmp(cmd, "refresh") == 0 && argc == 2) {
        return run_apt_update();
    }
    if ((strcmp(cmd, "install-pkg") == 0 ||
         strcmp(cmd, "remove-pkg") == 0 ||
         strcmp(cmd, "upgrade-pkg") == 0) && argc == 4) {
        if (!valid_pkg_name(argv[2])) return 2;
        return apply_plan(cmd, argv[2], argv[3]);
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
    fprintf(stderr, "Invalid subcommand or argument count for lumen-store-helper.\n");
    return 2;
}
