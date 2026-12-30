// SPDX-License-Identifier: GPL-2.0-or-later
// The small files a reading takes its figures from. Most stay open and are read again from their start,
// which costs a fraction of opening them. Private to the sampler: ProcSampler.m and SystemSensors.m.
//
// An open file of /proc or /sys costs memory no program is charged for: the kernel keeps a 4 KiB buffer
// for it, about 4.4 KiB in all. So few enough stay open to hold less than 2 MiB, however many processes
// there are, and fewer where the program may open few. The rest are opened, read and closed.
#pragma once
#import <Foundation/Foundation.h>
#import "SystemSensors.h"

// These are 1.94 MiB with the inode and name of each counted. An open folder has no buffer and holds less.
typedef enum { LAProcessFile, LASystemFile, LAFolderFile, LAKeptKinds } LAKeptKind;
#define LA_KEPT_MOST { 320, 100, 30 }

// One reading at a time, whichever thread takes it. Calls may nest. Within one, no file is read twice.
void LABeginReading(void);
void LAEndReading(void);
unsigned LAThisReading(void);     // its number, from 1
// open(), except that where no more files may be open it closes the kept ones and tries again. From any thread.
int LAOpenFile(const char *path, int flags);
// Asks whether one more file may stay open. If so it counts until LAGiveBack.
BOOL LAMayKeep(LAKeptKind kind);
void LAGiveBack(LAKeptKind kind);
NSUInteger LAKeptFiles(void);
// Closes the files and keeps what was read from them. In ProcSampler.m, for the processes' own.
void LACloseProcessFiles(void);
// Closes the system's files and forgets what they said.
void LAForgetFiles(void);

// The text of one file. It stays valid until its folder changes or LAForgetFiles.
typedef struct LAText {
    struct LAText *next;
    char *path, *text, *line;   // line: the first one without the blanks around it, or NULL
    unsigned long long hash, inode;
    size_t room;
    long length;                // -1 when it cannot be read
    int file;                   // open, or -1
    unsigned reading, change;   // when it was last read, and how often it said something else
    id made;                    // what the caller made of it, and of which text
    unsigned long long madeFrom;
} LAText;

// A sensor's name and limits may be this many readings old. Everything else is read at each.
enum { LAEveryReading = 1, LANameReadings = 30 };
// A file with a line for each thing it lists may come in pieces. LAWhole reads on to its end.
enum { LAWhole = 1 };
LAText *LARead(const char *path, unsigned readings, int whole);
// What is known of a file without opening it.
LAText *LATextAt(const char *path);
BOOL LAThere(const char *path);
// The number of the thing a path leads to, or 0. Asked once, until the folder it is in changes.
unsigned long long LAInode(const char *path);
// The whole first line as a number.
BOOL LADouble(const LAText *text, double *value);
BOOL LAInteger(const LAText *text, long long *value);
BOOL LACounter(const LAText *text, unsigned long long *value);
// The first line, made once for as long as it stays the same. nil without one.
NSString *LALine(LAText *text);

// The names in a folder, sorted, and what they stand for: a change forgets every file below it.
typedef struct LAFolder {
    struct LAFolder *next;
    char *path, *storage;
    const char **names;
    unsigned long long hash, sum;
    NSUInteger count;
    int file;
    unsigned reading;
} LAFolder;
LAFolder *LAList(const char *path);     // never NULL, empty when it cannot be read
BOOL LAHas(const LAFolder *folder, const char *name);

// `old` with one more reading of `width` figures when `append`. The caller releases `held`.
LATrack LAExtend(LATrack old, NSUInteger width, NSUInteger count, BOOL append, const double *values);
const double *LAColumn(LATrack track, NSUInteger column);

// What a graphics card's own sensors say, NAN for what it has not. Never call it for a suspended one.
typedef struct { double edge, hotspot, memory, fan, watts, coreClock, memoryClock; } LACardReadings;
void LAReadCard(const char *device, LACardReadings *out);
