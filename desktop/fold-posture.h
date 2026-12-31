/* SPDX-License-Identifier: GPL-2.0-only */
/* Included by labwc's tablet-mode.h. Call init only for a real libinput seat. */
#ifndef LUMEN_FOLD_POSTURE_H
#define LUMEN_FOLD_POSTURE_H

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include <wayland-server-core.h>

enum {
	/* Match the ChromeOS EC's default 180-degree threshold with 20° hysteresis. */
	LUMEN_FOLD_ENTER_DEGREES = 200,
	LUMEN_FOLD_LEAVE_DEGREES = 160,
	LUMEN_FOLD_SAMPLE_MS = 50,
	LUMEN_FOLD_IDLE_MS = 250,
	LUMEN_FOLD_HEARTBEAT_MS = 100,
	LUMEN_FOLD_STALE_MS = 200,
	LUMEN_FOLD_REOPEN_MS = 120,
	LUMEN_FOLD_RESCAN_MS = 1000,
};

enum lumen_fold_angle { LUMEN_FOLD_UNKNOWN, LUMEN_FOLD_OPEN, LUMEN_FOLD_BAND, LUMEN_FOLD_CLOSED };

struct lumen_fold_sample {
	uint64_t at;
	enum lumen_fold_angle angle;
};

struct lumen_fold_posture {
	struct wl_event_source *timer;
	struct wl_event_source *reader;
	int reader_fd;
	void (*changed)(void *, bool);
	void (*reopening)(void *);
	void *data;
	uint64_t angle_until;
	uint64_t reopen_at;
	enum lumen_fold_angle angle;
	bool angle_holds;
	bool switch_on;
	bool suppressed;
};

static uint64_t
lumen_fold_clock(void)
{
	struct timespec now = { 0 };
	/* A reading taken before suspend must age even while the computer sleeps. */
	clock_gettime(CLOCK_BOOTTIME, &now);
	return (uint64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

static void
lumen_fold_update(struct lumen_fold_posture *posture, uint64_t now)
{
	if (now >= posture->angle_until) {
		posture->angle_holds = false;
	}
	bool angle_holds = posture->angle_holds && posture->angle != LUMEN_FOLD_OPEN;
	bool suppress = posture->switch_on || angle_holds;
	uint64_t next = angle_holds && !posture->switch_on ? posture->angle_until : 0;
	if (suppress || !posture->suppressed) {
		posture->reopen_at = 0;
	} else {
		if (!posture->reopen_at) {
			posture->reopen_at = now + LUMEN_FOLD_REOPEN_MS;
			if (posture->reopening) posture->reopening(posture->data);
		}
		if (now < posture->reopen_at) {
			suppress = true;
			next = posture->reopen_at;
		} else {
			posture->angle_holds = false;
			posture->reopen_at = 0;
		}
	}
	if (posture->timer) {
		wl_event_source_timer_update(posture->timer, next ? (int)(next - now) : 0);
	}
	if (suppress != posture->suppressed) {
		posture->suppressed = suppress;
		posture->changed(posture->data, suppress);
	}
}

static void
lumen_fold_apply_sample(struct lumen_fold_posture *posture, struct lumen_fold_sample sample,
	uint64_t now)
{
	if (sample.angle != LUMEN_FOLD_UNKNOWN && sample.at <= now
			&& now - sample.at < LUMEN_FOLD_STALE_MS) {
		posture->angle_holds = sample.angle == LUMEN_FOLD_CLOSED
			|| (posture->angle_holds && now < posture->angle_until)
			|| (posture->reopen_at && sample.angle == LUMEN_FOLD_BAND);
		posture->angle = sample.angle;
		posture->angle_until = sample.at + LUMEN_FOLD_STALE_MS;
	}
	lumen_fold_update(posture, now);
}

static int
lumen_fold_timeout(void *data)
{
	lumen_fold_update(data, lumen_fold_clock());
	return 0;
}

static void
lumen_fold_posture_switch(struct lumen_fold_posture *posture, bool available, bool on)
{
	/* On device removal the compositor passes the remaining switches' state. */
	bool switch_on = available && on;
	if (posture->timer && posture->switch_on != switch_on) {
		posture->switch_on = switch_on;
		/* The switch alone holds the deck off. Sleep until it opens,
		 * then request a fresh angle during the reopening guard. */
		if (posture->reader) {
			send(posture->reader_fd, &switch_on, sizeof(switch_on), MSG_NOSIGNAL);
		}
		lumen_fold_update(posture, lumen_fold_clock());
	}
}

static ssize_t
lumen_fold_read_at(int dir, const char *name, char *buf, size_t size)
{
	int fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0) {
		return -1;
	}
	ssize_t count = read(fd, buf, size - 1);
	close(fd);
	if (count >= 0) {
		buf[count] = '\0';
	}
	return count;
}

static int
lumen_fold_find_sensor(int root)
{
	int scan = openat(root, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (scan < 0) {
		return -1;
	}
	DIR *dir = fdopendir(scan);
	if (!dir) {
		close(scan);
		return -1;
	}
	int found = -1;
	struct dirent *entry;
	while ((entry = readdir(dir))) {
		if (strncmp(entry->d_name, "iio:device", 10)) {
			continue;
		}
		int device = openat(root, entry->d_name, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
		if (device < 0) {
			continue;
		}
		char name[64];
		/* An unqualified IIO angle channel can measure something else. */
		ssize_t count = lumen_fold_read_at(device, "name", name, sizeof(name));
		if (count == sizeof("cros-ec-lid-angle\n") - 1 && !strcmp(name, "cros-ec-lid-angle\n")) {
			found = device;
			break;
		}
		close(device);
	}
	closedir(dir);
	return found;
}

static enum lumen_fold_angle
lumen_fold_parse_angle(const char *value, size_t count)
{
	char *end;
	long degrees = strtol(value, &end, 10);
	/* The EC returns 500 if the angle is unreliable, for example on its side. */
	if (end == value || degrees < 0 || degrees > 360
			|| (end != value + count && !(end + 1 == value + count && *end == '\n'))) {
		return LUMEN_FOLD_UNKNOWN;
	}
	if (degrees >= LUMEN_FOLD_ENTER_DEGREES) {
		return LUMEN_FOLD_CLOSED;
	}
	return degrees <= LUMEN_FOLD_LEAVE_DEGREES ? LUMEN_FOLD_OPEN : LUMEN_FOLD_BAND;
}

struct lumen_fold_reader {
	int socket;
	int root;
};

/* Only the worker touches sensor attributes. A stalled EC cannot delay seat
 * events or shutdown. Closing the main end wakes the worker between reads. */
static void *
lumen_fold_read_sensor(void *data)
{
	struct lumen_fold_reader reader = *(struct lumen_fold_reader *)data;
	free(data);
	struct pollfd peer = { .fd = reader.socket, .events = POLLIN };
	struct lumen_fold_sample sent = { 0 };
	int device = -1;
	int delay = 0;
	/* Give the built-in driver a short window to appear at session startup. */
	int startup_attempts = 3;
	int previous = -1;
	uint64_t moving_until = 0;
	for (;;) {
		int result = poll(&peer, 1, delay);
		if (result < 0 && errno == EINTR) {
			continue;
		}
		if (result != 0) {
			bool paused;
			if (result < 0 || recv(reader.socket, &paused, sizeof(paused), 0) != sizeof(paused))
				break;
			delay = paused ? -1 : 0;
			sent = (struct lumen_fold_sample){ 0 };
			continue;
		}
		if (device < 0) {
			device = lumen_fold_find_sensor(reader.root);
			if (device < 0) {
				if (startup_attempts > 0 && --startup_attempts == 0) {
					break;
				}
				delay = LUMEN_FOLD_RESCAN_MS;
				continue;
			}
			startup_attempts = 0;
		}
		delay = LUMEN_FOLD_IDLE_MS;
		struct lumen_fold_sample sample = { .at = lumen_fold_clock() };
		char value[32];
		ssize_t count = lumen_fold_read_at(device, "in_angl_raw", value, sizeof(value));
		if (count < 0) {
			close(device);
			device = -1;
			delay = LUMEN_FOLD_RESCAN_MS;
			continue;
		}
		if (count == sizeof(value) - 1) {
			continue;
		}
		sample.angle = lumen_fold_parse_angle(value, (size_t)count);
		if (sample.angle == LUMEN_FOLD_UNKNOWN) {
			continue;
		}
		/* A stationary laptop needs no compositor wakeups. Sample faster
		 * near the threshold or while moving through it. */
		int degrees = atoi(value);
		if (previous >= 0 && abs(degrees - previous) >= 3)
			moving_until = sample.at + 750;
		previous = degrees;
		if (sample.angle != LUMEN_FOLD_OPEN || sample.at < moving_until)
			delay = LUMEN_FOLD_SAMPLE_MS;
		/* Send changes immediately. At rest only a potentially folded reading needs renewal. */
		if (sample.angle != sent.angle || (sample.angle != LUMEN_FOLD_OPEN
				&& sample.at - sent.at >= LUMEN_FOLD_HEARTBEAT_MS)) {
			if (send(reader.socket, &sample, sizeof(sample), MSG_NOSIGNAL) == sizeof(sample)) {
				sent = sample;
			}
		}
	}
	if (device >= 0) {
		close(device);
	}
	close(reader.root);
	close(reader.socket);
	return NULL;
}

static void
lumen_fold_stop_reader(struct lumen_fold_posture *posture)
{
	if (posture->reader) {
		wl_event_source_remove(posture->reader);
		close(posture->reader_fd);
		posture->reader = NULL;
	}
}

static int
lumen_fold_readable(int fd, uint32_t mask, void *data)
{
	struct lumen_fold_posture *posture = data;
	struct lumen_fold_sample sample;
	ssize_t count;
	while ((count = recv(fd, &sample, sizeof(sample), 0)) == sizeof(sample)) {
		/* Keep crossings in order: a reading in the band can follow a fold. */
		lumen_fold_apply_sample(posture, sample, lumen_fold_clock());
	}
	if (count == 0 || (mask & (WL_EVENT_HANGUP | WL_EVENT_ERROR))) {
		lumen_fold_stop_reader(posture);
	}
	return 0;
}

static void
lumen_fold_start_reader(struct lumen_fold_posture *posture, struct wl_event_loop *loop,
	const char *root)
{
	int dir = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (dir < 0) {
		return;
	}
	int ends[2];
	if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_NONBLOCK | SOCK_CLOEXEC, 0, ends) < 0) {
		close(dir);
		return;
	}
	posture->reader_fd = ends[0];
	posture->reader = wl_event_loop_add_fd(loop, ends[0], WL_EVENT_READABLE, lumen_fold_readable, posture);
	struct lumen_fold_reader *reader = malloc(sizeof(*reader));
	if (reader && posture->reader) {
		*reader = (struct lumen_fold_reader){ .socket = ends[1], .root = dir };
		/* Keep process signals available to the compositor's event loop. */
		sigset_t all, saved;
		sigfillset(&all);
		pthread_t thread;
		if (pthread_sigmask(SIG_BLOCK, &all, &saved) == 0) {
			int error = pthread_create(&thread, NULL, lumen_fold_read_sensor, reader);
			pthread_sigmask(SIG_SETMASK, &saved, NULL);
			if (!error) {
				pthread_detach(thread);
				return;
			}
		}
	}
	free(reader);
	if (posture->reader) {
		lumen_fold_stop_reader(posture);
	} else {
		close(ends[0]);
	}
	close(ends[1]);
	close(dir);
}

static void
lumen_fold_posture_init_at(struct lumen_fold_posture *posture, struct wl_event_loop *loop,
	void (*changed)(void *, bool), void *data, const char *root)
{
	*posture = (struct lumen_fold_posture){ .changed = changed, .data = data };
	posture->timer = wl_event_loop_add_timer(loop, lumen_fold_timeout, posture);
	if (posture->timer && root) {
		lumen_fold_start_reader(posture, loop, root);
	}
}

static void
lumen_fold_posture_finish(struct lumen_fold_posture *posture)
{
	lumen_fold_stop_reader(posture);
	if (posture->timer) {
		wl_event_source_remove(posture->timer);
	}
	*posture = (struct lumen_fold_posture){ 0 };
}

#endif
