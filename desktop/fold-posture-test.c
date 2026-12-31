/* SPDX-License-Identifier: GPL-2.0-only */
#include <assert.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static atomic_bool stall_reads, read_stalled;
static atomic_uint reads;

static ssize_t
fixture_read(int fd, void *value, size_t size)
{
	if (atomic_load(&stall_reads)) {
		atomic_store(&read_stalled, true);
		struct timespec pause = { .tv_nsec = 5 * 1000 * 1000 };
		while (atomic_load(&stall_reads)) {
			nanosleep(&pause, NULL);
		}
	}
	atomic_fetch_add(&reads, 1);
	return read(fd, value, size);
}

#define read fixture_read
#include "fold-posture.h"
#undef read

struct changes {
	unsigned count;
	bool suppressed;
};

static void
changed(void *data, bool suppress)
{
	struct changes *changes = data;
	assert(changes->suppressed != suppress);
	changes->suppressed = suppress;
	changes->count++;
}

static void
dispatch_for(struct wl_event_loop *loop, int ms)
{
	uint64_t end = lumen_fold_clock() + ms;
	for (uint64_t now = lumen_fold_clock(); now < end; now = lumen_fold_clock()) {
		assert(wl_event_loop_dispatch(loop, (int)(end - now)) == 0);
	}
}

static void
await_angle(struct wl_event_loop *loop, struct lumen_fold_posture *posture,
	enum lumen_fold_angle angle, int timeout)
{
	uint64_t end = lumen_fold_clock() + timeout;
	while (posture->angle != angle && lumen_fold_clock() < end) {
		assert(wl_event_loop_dispatch(loop, 10) == 0);
	}
	assert(posture->angle == angle);
}

static void
test_switch(struct wl_event_loop *loop)
{
	struct lumen_fold_posture posture;
	struct changes changes = { 0 };
	lumen_fold_posture_init_at(&posture, loop, changed, &changes, "");
	assert(!posture.reader);
	lumen_fold_posture_switch(&posture, false, true);
	assert(changes.count == 0);
	lumen_fold_posture_switch(&posture, true, true);
	assert(changes.count == 1 && changes.suppressed);
	lumen_fold_posture_switch(&posture, true, false);
	dispatch_for(loop, 35);
	assert(changes.count == 1);
	lumen_fold_posture_switch(&posture, true, true);
	dispatch_for(loop, 145);
	assert(changes.count == 1);
	lumen_fold_posture_switch(&posture, false, false);
	assert(changes.suppressed);
	dispatch_for(loop, 145);
	assert(changes.count == 2 && !changes.suppressed);
	lumen_fold_posture_finish(&posture);
}

static void
write_attribute(const char *dir, const char *name, const char *value)
{
	char path[PATH_MAX], temp[PATH_MAX];
	assert(snprintf(path, sizeof(path), "%s/%s", dir, name) < (int)sizeof(path));
	assert(snprintf(temp, sizeof(temp), "%s/next", dir) < (int)sizeof(temp));
	FILE *file = fopen(temp, "w");
	assert(file && fputs(value, file) >= 0 && fclose(file) == 0);
	assert(rename(temp, path) == 0);
}

static void
test_angle(struct wl_event_loop *loop, const char *root)
{
	char sensor[PATH_MAX], generic[PATH_MAX], unplugged[PATH_MAX];
	assert(snprintf(sensor, sizeof(sensor), "%s/iio:device7", root) < (int)sizeof(sensor));
	assert(snprintf(generic, sizeof(generic), "%s/iio:device0", root) < (int)sizeof(generic));
	assert(snprintf(unplugged, sizeof(unplugged), "%s/unplugged", root) < (int)sizeof(unplugged));
	assert(mkdir(generic, 0700) == 0 && mkdir(sensor, 0700) == 0);
	write_attribute(generic, "name", "generic-angle\n");
	write_attribute(generic, "in_angl_raw", "360\n");
	int root_fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	assert(root_fd >= 0 && lumen_fold_find_sensor(root_fd) == -1);
	close(root_fd);
	write_attribute(sensor, "name", "cros-ec-lid-angle\n");
	write_attribute(sensor, "in_angl_raw", "160\n");

	struct lumen_fold_posture posture;
	struct changes changes = { 0 };
	lumen_fold_posture_init_at(&posture, loop, changed, &changes, root);
	assert(posture.reader && fcntl(posture.reader_fd, F_GETFD) == FD_CLOEXEC);
	await_angle(loop, &posture, LUMEN_FOLD_OPEN, 500);
	assert(changes.count == 0);
	unsigned before = atomic_load(&reads);
	dispatch_for(loop, 1050);
	unsigned idle = atomic_load(&reads) - before;
	assert(idle <= 5 && idle >= 2);
	write_attribute(sensor, "in_angl_raw", "199\n");
	await_angle(loop, &posture, LUMEN_FOLD_BAND, 500);
	assert(changes.count == 0);
	write_attribute(sensor, "in_angl_raw", "200\n");
	await_angle(loop, &posture, LUMEN_FOLD_CLOSED, 500);
	assert(changes.count == 1 && changes.suppressed);

	/* The hardware toggle has not arrived. A bounce into the laptop range
	 * followed by the threshold band still keeps the built-ins quiet. */
	write_attribute(sensor, "in_angl_raw", "160\n");
	await_angle(loop, &posture, LUMEN_FOLD_OPEN, 500);
	assert(changes.suppressed);
	write_attribute(sensor, "in_angl_raw", "180\n");
	await_angle(loop, &posture, LUMEN_FOLD_BAND, 500);
	dispatch_for(loop, 325);
	assert(changes.count == 1);
	write_attribute(sensor, "in_angl_raw", "160\n");
	await_angle(loop, &posture, LUMEN_FOLD_OPEN, 500);
	assert(changes.suppressed);
	dispatch_for(loop, 145);
	assert(changes.count == 2 && !changes.suppressed);

	write_attribute(sensor, "in_angl_raw", "360\n");
	await_angle(loop, &posture, LUMEN_FOLD_CLOSED, 500);
	lumen_fold_posture_switch(&posture, true, true);
	write_attribute(sensor, "in_angl_raw", "500\n");
	dispatch_for(loop, 100);
	before = atomic_load(&reads);
	dispatch_for(loop, 1050);
	assert(atomic_load(&reads) == before);
	printf("Idle angle reads over 1.05 s: laptop %u, folded 0.\n", idle);
	assert(changes.count == 3 && changes.suppressed);
	lumen_fold_posture_switch(&posture, false, false);
	dispatch_for(loop, 145);
	assert(changes.count == 4 && !changes.suppressed);

	/* A removed attribute ages out while the sampler looks for its replacement. */
	write_attribute(sensor, "in_angl_raw", "360\n");
	dispatch_for(loop, 325);
	assert(changes.count == 5 && changes.suppressed);
	char angle_path[PATH_MAX];
	assert(snprintf(angle_path, sizeof(angle_path), "%s/in_angl_raw", sensor) < (int)sizeof(angle_path));
	assert(unlink(angle_path) == 0 && rename(sensor, unplugged) == 0);
	dispatch_for(loop, 350);
	assert(changes.count == 6 && !changes.suppressed);
	assert(rename(unplugged, sensor) == 0);
	write_attribute(sensor, "in_angl_raw", "240\n");
	dispatch_for(loop, 1150);
	assert(changes.count == 7 && changes.suppressed);

	/* A hardware read stuck off-thread neither holds the seat nor keeps a
	 * stale angle alive. Shutdown can drop the source while the read is stuck. */
	atomic_store(&stall_reads, true);
	dispatch_for(loop, 350);
	assert(atomic_load(&read_stalled));
	assert(changes.count == 8 && !changes.suppressed);
	lumen_fold_posture_switch(&posture, true, true);
	assert(changes.count == 9 && changes.suppressed);
	int reader_fd = posture.reader_fd;
	lumen_fold_posture_finish(&posture);
	assert(fcntl(reader_fd, F_GETFD) == -1 && errno == EBADF);
	atomic_store(&stall_reads, false);
	dispatch_for(loop, 125);
	assert(changes.count == 9);
}

static void
test_stale_sample(void)
{
	struct changes changes = { 0 };
	struct lumen_fold_posture posture = { .changed = changed, .data = &changes };
	struct lumen_fold_sample sample = { .at = 1000, .angle = LUMEN_FOLD_CLOSED };
	lumen_fold_apply_sample(&posture, sample, 1200);
	assert(changes.count == 0);
	lumen_fold_apply_sample(&posture, sample, 999);
	assert(changes.count == 0);
	lumen_fold_apply_sample(&posture, sample, 1199);
	assert(changes.count == 1 && changes.suppressed);
	lumen_fold_apply_sample(&posture, (struct lumen_fold_sample){ 1210, LUMEN_FOLD_BAND }, 1210);
	lumen_fold_update(&posture, 1330);
	assert(changes.count == 2 && !changes.suppressed);
}

static void
test_coalesced_crossing(void)
{
	int ends[2];
	assert(socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_NONBLOCK | SOCK_CLOEXEC, 0, ends) == 0);
	struct changes changes = { 0 };
	struct lumen_fold_posture posture = { .changed = changed, .data = &changes };
	struct lumen_fold_sample sample = { .at = lumen_fold_clock(), .angle = LUMEN_FOLD_CLOSED };
	assert(send(ends[1], &sample, sizeof(sample), MSG_NOSIGNAL) == sizeof(sample));
	sample.angle = LUMEN_FOLD_BAND;
	assert(send(ends[1], &sample, sizeof(sample), MSG_NOSIGNAL) == sizeof(sample));
	lumen_fold_readable(ends[0], WL_EVENT_READABLE, &posture);
	assert(changes.count == 1 && changes.suppressed && posture.angle == LUMEN_FOLD_BAND);
	close(ends[0]);
	close(ends[1]);
}

int
main(int argc, char **argv)
{
	assert(argc == 2);
	assert(lumen_fold_parse_angle("0\n", 2) == LUMEN_FOLD_OPEN);
	assert(lumen_fold_parse_angle("360\n", 4) == LUMEN_FOLD_CLOSED);
	assert(lumen_fold_parse_angle("500\n", 4) == LUMEN_FOLD_UNKNOWN);
	assert(lumen_fold_parse_angle("-1\n", 3) == LUMEN_FOLD_UNKNOWN);
	assert(lumen_fold_parse_angle("361\n", 4) == LUMEN_FOLD_UNKNOWN);
	assert(lumen_fold_parse_angle("350m\n", 5) == LUMEN_FOLD_UNKNOWN);
	assert(lumen_fold_parse_angle("300\n10\n", 7) == LUMEN_FOLD_UNKNOWN);
	assert(lumen_fold_parse_angle("", 0) == LUMEN_FOLD_UNKNOWN);
	test_stale_sample();
	test_coalesced_crossing();
	struct wl_event_loop *loop = wl_event_loop_create();
	assert(loop);
	test_switch(loop);
	test_angle(loop, argv[1]);
	wl_event_loop_destroy(loop);
	puts("Fold posture passed (switch, hinge, signal loss and shutdown).");
}
