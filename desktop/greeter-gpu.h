/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef LUMEN_GREETER_GPU_H
#define LUMEN_GREETER_GPU_H
#include <dirent.h>
#include <errno.h>
#include <stdbool.h>
#include <string.h>

/* Inspect connector names without opening the GPU or polling its ports.
 * A writeback connector captures frames, it cannot drive a display.
 * Keep even unplugged display connectors for later hotplug. */
static bool
lumen_writeback_only(const char *path, const char *card)
{
	if (!path || !card) {
		return false;
	}
	DIR *dir = opendir(path);
	if (!dir) {
		return false;
	}
	size_t len = strlen(card);
	bool writeback = false;
	struct dirent *entry;
	errno = 0;
	while ((entry = readdir(dir))) {
		const char *name = entry->d_name;
		if (strncmp(name, card, len) || name[len] != '-') {
			continue;
		}
		if (strncmp(name + len + 1, "Writeback-", 10)) {
			writeback = false;
			break;
		}
		writeback = true;
	}
	bool result = writeback && !errno;
	closedir(dir);
	return result;
}
#endif
