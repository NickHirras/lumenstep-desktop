// SPDX-License-Identifier: GPL-2.0-or-later
#import "Whereabouts.h"
#import "ProcessSource.h"
#import "../kit/LumenContainerLink.h"
#include <limits.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>

// The start of one of a process's files, ended with 0. These are small, and a process that ends between
// opening and reading simply gives nothing.
static BOOL readProcessFile(pid_t pid, const char *name, char *text, size_t size) {
    if (pid <= 0) return NO;
    char path[PATH_MAX];
    snprintf(path,sizeof(path),"%s/%d/%s",LAProcessRoot(),(int)pid,name);
    FILE *file = fopen(path,"r");
    if (!file) return NO;
    size_t length = fread(text,1,size-1,file);
    fclose(file);
    text[length] = 0;
    return length > 0;
}

NSString *LATerminalOf(pid_t pid) {
    char text[1024];
    if (!readProcessFile(pid,"stat",text,sizeof(text))) return nil;
    // The name may hold spaces and parentheses, so the fields are counted from the last one.
    char *end = strrchr(text,')'), state = 0;
    int parent = 0, group = 0, session = 0, terminal = 0, used = 0;
    // The space after the terminal shows that its number was not cut short.
    if (!end || sscanf(end+1," %c %d %d %d %d%n",&state,&parent,&group,&session,&terminal,&used) != 5 ||
        end[1+used] != ' ' || state == 'Z' || state == 'X') return nil;
    // The kernel prints the device number signed. The high bits of the minor sit above the major.
    unsigned device = (unsigned)terminal;
    unsigned major = (device >> 8) & 0xfff;
    unsigned minor = (device & 0xff) | ((device >> 12) & 0xfff00);
    // Unix98 pseudo-terminals have eight majors of 256 each.
    if (major < 136 || major > 143) return nil;
    return [NSString stringWithFormat:@"/dev/pts/%u",(major-136)*256 + minor];
}

// Podman's ids are exactly this, so nothing else is taken for one.
static BOOL isContainerID(NSString *text) {
    if ([text length] != 64) return NO;
    for (NSUInteger i = 0; i < 64; i++) {
        unichar c = [text characterAtIndex:i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return NO;
    }
    return YES;
}

NSString *LAContainerOfUnit(NSString *unit) {
    // A conmon scope fails the length: what follows "libpod-" must be the id alone.
    if (![unit hasPrefix:@"libpod-"] || ![unit hasSuffix:@".scope"] || [unit length] != 7+64+6) return nil;
    NSString *container = [unit substringWithRange:NSMakeRange(7,64)];
    return isContainerID(container) ? container : nil;
}

NSString *LAContainerOf(pid_t pid) {
    char text[8192];
    if (!readProcessFile(pid,"cgroup",text,sizeof(text))) return nil;
    char *line = text;
    while (line && strncmp(line,"0::/",4)) {
        line = strchr(line,'\n');
        if (line) line++;
    }
    if (!line) return nil;
    line += 3;
    line[strcspn(line,"\n")] = 0;
    NSString *group = [NSString stringWithUTF8String:line];
    // The container keeps its processes in groups below its scope. The innermost such scope is theirs,
    // should one container run inside another.
    for (NSString *part in [[group pathComponents] reverseObjectEnumerator]) {
        NSString *container = LAContainerOfUnit(part);
        if (container) return container;
    }
    return nil;
}

NSArray *LAContainerShellCommand(NSString *container) {
    if (!isContainerID(container)) return nil;
    return [NSArray arrayWithObjects:@"/usr/bin/podman",@"exec",@"-it",container,@"sh",@"-c",
            @LMContainerShellScript,nil];
}

NSString *LATerminalShowing(pid_t pid) {
    NSString *terminal = LATerminalOf(pid);
    struct stat ours, its;
    long inside = -1;
    BOOL apart = NO;
    // What the process reads and writes says whose terminals its own is one of.
    for (int file = 0; terminal && file < 3 && !stat("/dev/pts",&ours); file++) {
        char path[64];
        snprintf(path,sizeof(path),"/proc/%d/fd/%d",(int)pid,file);
        if (stat(path,&its) || !S_ISCHR(its.st_mode) || major(its.st_rdev) < 136 || major(its.st_rdev) > 143 ||
            (long)((major(its.st_rdev)-136)*256 + minor(its.st_rdev)) != [[terminal lastPathComponent] intValue]) continue;
        if (its.st_dev == ours.st_dev) return terminal;
        inside = [[terminal lastPathComponent] intValue];
        apart = YES;
        break;
    }
    NSString *container = LAContainerOf(pid);
    if (!container) return apart ? nil : terminal;
    pid_t shows = LMContainerClient([container UTF8String],inside);
    return shows ? LATerminalOf(shows) : nil;
}
