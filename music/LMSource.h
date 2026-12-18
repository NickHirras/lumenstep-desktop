// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import "LMModels.h"
#include <gio/gio.h>
#include <sys/mman.h>

// Keep credentials out of argv. Feed the worker from an anonymous file so an
// arbitrarily long request cannot block the UI waiting for a pipe reader.
static GSubprocess *sourceWorker(NSDictionary *request) {
    NSString *script=[[NSBundle mainBundle] pathForResource:@"sources" ofType:@"py"];
    NSData *bytes=[NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
    if (!bytes || !script) return NULL;
    int fd=memfd_create("listen-request",MFD_CLOEXEC);
    if (fd<0) return NULL;
    FILE *input=fdopen(fd,"w+");
    if (!input) { close(fd); return NULL; }
    if (fwrite([bytes bytes],1,[bytes length],input)!=[bytes length] || fseek(input,0,SEEK_SET)) {
        fclose(input); return NULL;
    }
    GSubprocessLauncher *launcher=g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_STDOUT_PIPE | G_SUBPROCESS_FLAGS_STDERR_PIPE);
    g_subprocess_launcher_take_stdin_fd(launcher,dup(fileno(input)));
    fclose(input);
    GSubprocess *worker=g_subprocess_launcher_spawn(launcher,NULL,"/usr/bin/python3","-I",
        [script fileSystemRepresentation],NULL);
    g_object_unref(launcher);
    return worker;
}

static void stopWorker(GSubprocess **worker) {
    if (*worker) {
        g_subprocess_force_exit(*worker);
        g_clear_object(worker);
    }
}

// -1 means failure, -2 would block, 0 is EOF.
static gssize readWorker(GSubprocess *worker, void *buffer, size_t length) {
    if (!worker) return -1;
    GInputStream *out=g_subprocess_get_stdout_pipe(worker);
    GError *error=NULL;
    gssize n=g_pollable_input_stream_read_nonblocking(G_POLLABLE_INPUT_STREAM(out),buffer,length,NULL,&error);
    if (g_error_matches(error,G_IO_ERROR,G_IO_ERROR_WOULD_BLOCK)) n=-2;
    g_clear_error(&error);
    return n;
}
