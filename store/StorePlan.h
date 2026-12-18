// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#include <string.h>

// These machine records include old/new versions, architectures and sources.
// Human-readable APT notices (including lock warnings) vary with privileges.
static inline int store_plan_record(const char *line) {
    return !strncmp(line, "Inst ", 5) || !strncmp(line, "Remv ", 5)
        || !strncmp(line, "Purg ", 5) || !strncmp(line, "Conf ", 5);
}
#define STORE_PLAN_LIMIT (96 * 1024)
#define STORE_STALE 42
