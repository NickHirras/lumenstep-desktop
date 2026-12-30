// SPDX-License-Identifier: GPL-2.0-or-later
// Where a process runs, for the commands that take a person there: the terminal it was started on, and the
// container it is in. Everything here reads a few small files of the process and starts no program, so it may
// be asked while a menu opens.
#import <Foundation/Foundation.h>
#include <sys/types.h>

// The terminal a process is on, as "/dev/pts/7", from its own record of it. Nil when it has none, when it has
// ended, or when its terminal is not a pseudo-terminal (a console or a serial line shows no tab to go to).
NSString *LATerminalOf(pid_t pid);

// The container that a systemd unit stands for, as the 64 hexadecimal digits Podman gives it, from the unit's
// name alone ("libpod-<id>.scope"). Nil for any other unit, a conmon scope included, and for nil.
NSString *LAContainerOfUnit(NSString *unit);

// The same for a process, from its control group, which is read anew. Nil when it is in no container.
NSString *LAContainerOf(pid_t pid);

// What to run in a terminal for a shell inside that container: Podman, told to give bash where the image has
// one and sh where it has not. Nil unless `container` is 64 hexadecimal digits, so nothing a process could
// name itself ever reaches a command line.
NSArray *LAContainerShellCommand(NSString *container);
