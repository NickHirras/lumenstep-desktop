/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Changes the password of the account that runs it, for the sheet in System
 * Settings -> Users. It has no privileges of its own. It answers Ubuntu's own
 * passwd on a private terminal, so the system's rules for a password apply and
 * the sign-in keyring takes the new password too.
 *
 * Standard input: the current password and the new one, each ended by a zero
 * byte. The current one is empty for an account that has none. Standard output:
 * one JSON object per line. {"stage":"final"} once the change can no longer be
 * taken back, then one of
 *   {"result":"changed"}
 *   {"result":"refused","field":"current"}
 *   {"result":"refused","field":"new","why":"short|simple|same|similar|used|other","said":"…"}
 *   {"result":"canceled"}
 *   {"result":"failed","why":"input|missing|silent|busy|wait|other|unsure","said":"…"}
 * "said" is passwd's own sentence, for a reason this program does not know.
 * "unsure" means passwd was given everything and never said how it ended.
 *
 * SIGTERM cancels until the last answer is given. After that passwd may be
 * writing the change down, and it is left to finish.
 *
 * Neither password is ever an argument, a variable or a file. They are kept in
 * one block that cannot be swapped out or dumped, and wiped on every way out.
 */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pty.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define PASSWD "/usr/bin/passwd"
enum { LONGEST = 511 };  /* what PAM accepts for one answer, without its end */
/* Seconds passwd may be silent: before its first question, after an answer
 * (a wrong password is answered late on purpose), and after the last one. */
enum { TO_ASK = 10, TO_ANSWER = 15, TO_FINISH = 25 };
/* How long it may still take once Settings has been told that it is unclear. */
enum { TO_LET_GO = 600 };

static struct {
    char given[2 * (LONGEST + 1) + 1];
    char line[LONGEST + 2];
} secret;
static volatile sig_atomic_t canceled;

static void cancel(int number) { (void)number; canceled = 1; }

static void leave(int status) {
    explicit_bzero(&secret, sizeof secret);
    _exit(status);
}

/* Writes one report. Each word but the sentence is one of this program's own,
 * and only plain printable text of the sentence is let through. */
static void report(const char *kind, const char *word, const char *field, const char *why, const char *said) {
    char line[1200];
    int at = snprintf(line, sizeof line, "{\"%s\":\"%s\"", kind, word);
    if (field) at += snprintf(line + at, sizeof line - at, ",\"field\":\"%s\"", field);
    if (why) at += snprintf(line + at, sizeof line - at, ",\"why\":\"%s\"", why);
    if (said) {
        at += snprintf(line + at, sizeof line - at, ",\"said\":\"");
        for (; *said && at < (int)sizeof line - 8; said++)
            if (*said >= ' ' && *said < 127 && *said != '"' && *said != '\\') line[at++] = *said;
        line[at++] = '"';
    }
    line[at++] = '}';
    line[at++] = '\n';
    ssize_t written = write(STDOUT_FILENO, line, at);
    (void)written;  /* Settings may be gone. The change goes on. */
}
static void failed(const char *why, const char *said) { report("result", "failed", NULL, why, said); }
static void refused(const char *field, const char *why, const char *said) { report("result", "refused", field, why, said); }

static long long now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

/* Ends passwd before it was given the last answer: it loses its terminal,
 * which reaches it even while it runs as root. */
static void drop(pid_t child, int terminal) {
    close(terminal);
    kill(child, SIGTERM);
    for (int i = 0; i < 20; i++) {
        if (waitpid(child, NULL, WNOHANG) == child) return;
        usleep(50000);
    }
    kill(child, SIGKILL);
}

static bool answer(int terminal, const char *password) {
    size_t length = strlen(password);
    memcpy(secret.line, password, length);
    secret.line[length++] = '\n';
    bool sent = write(terminal, secret.line, length) == (ssize_t)length;
    explicit_bzero(secret.line, sizeof secret.line);
    return sent;
}

/* Which reason a sentence of pam_unix, pam_pwquality or pam_pwhistory gives. */
static const char *reason(const char *said) {
    static const struct { const char *words, *why; } known[] = {
        {"choose a longer", "short"}, {"shorter than", "short"}, {"too short", "short"},
        {"must be different", "same"}, {"same as the old", "same"}, {"unchanged", "same"},
        {"has not been changed", "same"}, {"no password supplied", "short"},
        {"too similar", "similar"}, {"just case", "similar"}, {"case changes only", "similar"},
        {"wrapped", "similar"}, {"rotated", "similar"},
        {"already used", "used"}, {"been already", "used"},
        {"too simple", "simple"}, {"palindrome", "simple"}, {"dictionary", "simple"},
        {"simplistic", "simple"}, {"systematic", "simple"}, {"different characters", "simple"},
        {"contains less than", "simple"}, {"contains the user name", "simple"}, {"character classes", "simple"},
        {"consecutively", "simple"}, {"monotonic", "simple"},
    };
    for (size_t i = 0; i < sizeof known / sizeof *known; i++)
        if (strcasestr(said, known[i].words)) return known[i].why;
    return "other";
}

/* The first thing said since the last answer, without "passwd: " and "BAD
 * PASSWORD: " before it: PAM gives the reason, and passwd's own line after it
 * only says that it did not work. It never repeats a password, and a line that
 * does is not passed on. */
static void keep(char *said, size_t size, const char *line) {
    static const char *const before[] = {"passwd: ", "BAD PASSWORD: ", "Bad: "};
    const char *given = secret.given, *wanted = given + strlen(given) + 1;
    if (*said || (*given && strstr(line, given)) || strstr(line, wanted)) return;
    for (size_t i = 0; i < sizeof before / sizeof *before; i++)
        if (!strncmp(line, before[i], strlen(before[i]))) line += strlen(before[i]);
    if (!*line || !strncasecmp(line, "Changing password for", 21) || !strcasecmp(line, "password unchanged")) return;
    snprintf(said, size, "%s", line);
}

typedef enum { ASKS_NOTHING, ASKS_CURRENT, ASKS_NEW, ASKS_AGAIN, ASKS_SOMETHING } Question;

/* What passwd waits for, from the end of what it wrote. */
static Question question(const char *tail) {
    size_t length = strlen(tail);
    while (length && tail[length - 1] == ' ') length--;
    if (!length || tail[length - 1] != ':') return ASKS_NOTHING;
    if (!strcasestr(tail, "password")) return ASKS_SOMETHING;
    if (strcasestr(tail, "retype") || strcasestr(tail, "re-enter") || strcasestr(tail, "again")) return ASKS_AGAIN;
    return strcasestr(tail, "new") ? ASKS_NEW : ASKS_CURRENT;
}

static bool readSecrets(void) {
    size_t length = 0;
    for (;;) {
        ssize_t got = read(STDIN_FILENO, secret.given + length, sizeof secret.given - length);
        if (got < 0 && errno == EINTR && !canceled) continue;
        if (got <= 0) break;
        length += got;
        if (length == sizeof secret.given) return false;
    }
    /* Exactly two, each short enough for PAM, and nothing a terminal would act on. */
    if (length < 2 || secret.given[length - 1]) return false;
    size_t first = strlen(secret.given), second = strlen(secret.given + first + 1);
    if (first + second + 2 != length || first > LONGEST || !second || second > LONGEST) return false;
    for (size_t i = 0; i < length; i++)
        if (secret.given[i] && ((unsigned char)secret.given[i] < ' ' || secret.given[i] == 127)) return false;
    return true;
}

int main(void) {
    struct rlimit none = {0, 0};
    struct sigaction on = {.sa_handler = cancel};
    prctl(PR_SET_DUMPABLE, 0);
    setrlimit(RLIMIT_CORE, &none);
    mlock(&secret, sizeof secret);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGCHLD, SIG_DFL);
    sigaction(SIGTERM, &on, NULL);
    if (!readSecrets()) {
        if (canceled) report("result", "canceled", NULL, NULL, NULL);
        else failed("input", NULL);
        leave(1);
    }
    const char *current = secret.given, *wanted = current + strlen(current) + 1;

    if (access(PASSWD, X_OK)) {
        failed("missing", NULL);
        leave(1);
    }
    /* Nothing typed on this terminal is ever shown on it, from the start. */
    struct termios quiet;
    memset(&quiet, 0, sizeof quiet);
    quiet.c_iflag = ICRNL;
    quiet.c_oflag = OPOST;
    quiet.c_cflag = CREAD | CS8 | B38400;
    quiet.c_lflag = ICANON;
    quiet.c_cc[VMIN] = 1;
    int terminal;
    pid_t child = forkpty(&terminal, NULL, &quiet, NULL);
    if (child < 0) {
        failed("missing", NULL);
        leave(1);
    }
    if (!child) {
        explicit_bzero(&secret, sizeof secret);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        /* Its questions are told apart by their words. */
        setenv("LC_ALL", "C", 1);
        execl(PASSWD, "passwd", (char *)NULL);
        _exit(127);
    }
    fcntl(terminal, F_SETFL, O_NONBLOCK);

    char tail[512] = "", said[512] = "";
    size_t length = 0;
    bool gaveCurrent = false, gaveNew = false, gaveAll = false, unsure = false;
    long long until = now() + TO_ASK * 1000LL;
    for (;;) {
        if (canceled && !gaveAll) {
            drop(child, terminal);
            report("result", "canceled", NULL, NULL, NULL);
            leave(1);
        }
        long long left = until - now();
        if (left <= 0) {
            if (unsure) leave(1);
            if (!gaveAll) {
                drop(child, terminal);
                failed("silent", NULL);
                leave(1);
            }
            failed("unsure", NULL);
            unsure = true;
            explicit_bzero(&secret, sizeof secret);
            until = now() + TO_LET_GO * 1000LL;
            continue;
        }
        struct pollfd ready = {.fd = terminal, .events = POLLIN};
        if (poll(&ready, 1, left < 200 ? (int)left : 200) <= 0) continue;
        char chunk[256];
        ssize_t got = read(terminal, chunk, sizeof chunk);
        if (got < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (got <= 0) break;  /* passwd closed the terminal: it has ended */
        for (ssize_t i = 0; i < got; i++) {
            if (chunk[i] == '\r') continue;
            if (chunk[i] == '\n') {
                if (question(tail) == ASKS_NOTHING) keep(said, sizeof said, tail);
                length = 0;
            } else if (length < sizeof tail - 1) tail[length++] = chunk[i];
            tail[length] = 0;
        }
        Question asked = question(tail);
        if (asked == ASKS_NOTHING || unsure) continue;
        /* It asks for a new password again only after turning one down. */
        if (asked == ASKS_NEW && gaveNew) {
            drop(child, terminal);
            refused("new", reason(said), said);
            leave(1);
        }
        const char *reply = asked == ASKS_CURRENT && !gaveCurrent ? current
            : asked == ASKS_NEW ? wanted : asked == ASKS_AGAIN && gaveNew && !gaveAll ? wanted : NULL;
        if (!reply || (asked == ASKS_CURRENT && gaveNew)) {
            drop(child, terminal);
            failed("other", tail);
            leave(1);
        }
        if (asked == ASKS_CURRENT && !*current) {
            drop(child, terminal);
            refused("current", NULL, NULL);
            leave(1);
        }
        if (asked == ASKS_AGAIN) {
            /* The last moment to stop. From here passwd is left to finish. */
            struct sigaction off = {.sa_handler = SIG_IGN};
            sigaction(SIGTERM, &off, NULL);
            if (canceled) continue;
            gaveAll = true;
            report("stage", "final", NULL, NULL, NULL);
        }
        gaveCurrent |= asked == ASKS_CURRENT;
        gaveNew |= asked == ASKS_NEW;
        said[0] = 0;
        length = 0;
        tail[0] = 0;
        answer(terminal, reply);
        until = now() + (gaveAll ? TO_FINISH : TO_ANSWER) * 1000LL;
    }

    /* The terminal is closed. passwd's own word is its exit status. */
    int status = 0;
    pid_t ended = 0;
    for (int i = 0; i < 100 && (ended = waitpid(child, &status, WNOHANG)) == 0; i++) usleep(50000);
    if (unsure) leave(1);
    if (ended == child && WIFEXITED(status) && !WEXITSTATUS(status) && gaveAll) {
        report("result", "changed", NULL, NULL, NULL);
        leave(0);
    }
    if (ended != child || (gaveAll && !WIFEXITED(status))) failed("unsure", NULL);
    else if (WIFEXITED(status) && WEXITSTATUS(status) == 127) failed("missing", NULL);
    else if (strcasestr(said, "lock busy") || strcasestr(said, "try again later")) failed("busy", NULL);
    else if (strcasestr(said, "wait longer")) failed("wait", NULL);
    /* Turned down before a new password was asked for: the current one was wrong. */
    else if (gaveCurrent && !gaveNew && !strcasestr(said, "authentication information cannot"))
        refused("current", NULL, NULL);
    else if (gaveNew && strcmp(reason(said), "other")) refused("new", reason(said), said);
    else failed("other", said);
    leave(1);
}
