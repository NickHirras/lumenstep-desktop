// SPDX-License-Identifier: GPL-2.0-or-later
// Where the processes are read from. That is /proc, unless a test names a folder
// of made-up ones with LUMEN_ACTIVITY_PROCESS_ROOT. Such a folder holds what
// /proc would, and a file `reading` with what else a sample takes from the
// computer: one "name value" per line.
//
//   clock 12.25          seconds on the steady clock, for every rate. Above 0.
//   wall 1700000000.0    seconds since 1970, for the time in the reports
//   tick 100             clock ticks in a second
//   page 4096            bytes in a page of memory
//   user 1000 lumen      one line for each account that has a process
//
// The numbers of made-up processes are not real ones, so nothing that signals or
// changes a process runs while the folder is named.
#pragma once
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static inline BOOL LAMadeUpProcesses(void) {
    const char *root = getenv("LUMEN_ACTIVITY_PROCESS_ROOT");
    return root && *root;
}

static inline const char *LAProcessRoot(void) {
    return LAMadeUpProcesses() ? getenv("LUMEN_ACTIVITY_PROCESS_ROOT") : "/proc";
}

// A file that is not one process's, such as "stat" or "meminfo".
static inline FILE *LAOpenSystemFile(const char *name) {
    char path[4096];
    snprintf(path,sizeof(path),"%s/%s",LAProcessRoot(),name);
    return fopen(path,"r");
}

// The text after "name " on its line of the made-up folder's `reading`.
static inline BOOL LAReadingFact(const char *name, char *value, size_t size) {
    FILE *file = LAOpenSystemFile("reading");
    if (!file) return NO;
    char line[256];
    size_t length = strlen(name);
    BOOL found = NO;
    while (!found && fgets(line,sizeof(line),file)) {
        if (strncmp(line,name,length) || line[length] != ' ') continue;
        line[strcspn(line,"\n")] = 0;
        snprintf(value,size,"%s",line+length+1);
        found = YES;
    }
    fclose(file);
    return found;
}

static inline double LAReadingNumber(const char *name, double otherwise) {
    char value[256];
    return LAReadingFact(name,value,sizeof(value)) ? strtod(value,NULL) : otherwise;
}

// The steady clock that rates are measured against.
static inline double LAReadingClock(void) {
    if (LAMadeUpProcesses()) return LAReadingNumber("clock",0);
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
    return 0.0;
}
