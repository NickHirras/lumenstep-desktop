// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <gio/gio.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

// Hands one Keep on Desktop request to the Widgets broker. Returns 1 when sent,
// 2 when left for Widgets to pick up, and 0 on failure.
static int lumenSendWidgetBrokerOp(NSDictionary *payload) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload options:0 error:NULL];
    const char *run = getenv("LUMEN_RUN");
    if (!run || !run[0]) run = getenv("XDG_RUNTIME_DIR");
    if (!json || !run || !run[0]) return 0;
    NSMutableData *line = [NSMutableData dataWithData:json];
    [line appendBytes:"\n" length:1];

    struct sockaddr_un address;
    memset(&address, 0, sizeof address);
    address.sun_family = AF_UNIX;
    int length = snprintf(address.sun_path, sizeof address.sun_path, "%s/lumen-widgets.sock", run);
    int fd = length > 0 && (size_t)length < sizeof address.sun_path
        ? socket(AF_UNIX, SOCK_STREAM, 0) : -1;
    if (fd >= 0) {
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        struct timeval wait = { 1, 500000 };
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof wait);
        BOOL sent = NO;
        if (connect(fd, (struct sockaddr *)&address, sizeof address) == 0) {
            // Drain the state snapshot the broker greets each client with.
            char reply[4096];
            ssize_t got;
            size_t total = 0;
            while ((got = recv(fd, reply, sizeof reply, 0)) > 0 && total < 8 * 1024 * 1024) {
                total += (size_t)got;
                if (memchr(reply, '\n', (size_t)got)) break;
            }
            const char *bytes = [line bytes];
            size_t left = [line length];
            while (left > 0 && (got = send(fd, bytes, left, MSG_NOSIGNAL)) > 0) {
                bytes += got;
                left -= (size_t)got;
            }
            sent = left == 0;
            if (sent) {
                wait.tv_sec = 0;
                wait.tv_usec = 400000;
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
                got = recv(fd, reply, sizeof reply, 0);
            }
        }
        close(fd);
        if (sent) return 1;
    }

    NSString *launcher = @"/usr/lib/lumenstep/show-notifications";
    BOOL canLaunch = [[NSFileManager defaultManager] isExecutableFileAtPath:launcher];
    NSArray *arguments = nil;
    NSString *op = [payload objectForKey:@"op"];
    if ([op isEqualToString:@"widget_import_preview"]) {
        if (!canLaunch) return 0;
        arguments = [NSArray arrayWithObjects:@"widgets", [payload objectForKey:@"path"], nil];
    } else {
        int file = open([[[NSString stringWithUTF8String:run]
            stringByAppendingPathComponent:@"lumen-widgets-pending.jsonl"] fileSystemRepresentation],
            O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (file < 0) return 0;
        BOOL queued = fchmod(file, 0600) == 0 &&
            write(file, [line bytes], [line length]) == (ssize_t)[line length];
        close(file);
        if (!queued) return 0;
        arguments = [NSArray arrayWithObjects:@"widgets", @"--background-drain", nil];
    }
    if (canLaunch) {
        @try {
            [NSTask launchedTaskWithLaunchPath:launcher arguments:arguments];
        } @catch (NSException *exception) {
            NSLog(@"Keep on Desktop: %@", [exception reason]);
        }
    }
    return 2;
}

static BOOL filesAssociationsEnabled(void)
{
    return installedSession() || getenv("LUMEN_FILES_ENABLE_ASSOCIATIONS") != NULL;
}

static NSString *filesStockReplacementDesktopID(NSString *desktopID)
{
    static NSDictionary *map = nil;
    if (!map) {
        map = [[NSDictionary alloc] initWithObjectsAndKeys:
            @"org.lumenstep.contacts.desktop", @"AddressManager.desktop",
            @"org.lumenstep.contacts.desktop", @"LumenContacts.desktop",
            @"org.lumenstep.mail.desktop", @"GNUMail.desktop",
            @"org.lumenstep.mail.desktop", @"LumenMail.desktop",
            @"org.lumenstep.files.desktop", @"GWorkspace.desktop",
            @"org.lumenstep.files.desktop", @"LumenFiles.desktop",
            @"org.lumenstep.interface-builder.desktop", @"Gorm.desktop",
            @"org.lumenstep.interface-builder.desktop", @"InterfaceBuilder.desktop",
            @"org.lumenstep.preview.desktop", @"Preview.desktop",
            @"org.lumenstep.projectcenter.desktop", @"ProjectCenter.desktop",
            @"org.lumenstep.calendar.desktop", @"SimpleAgenda.desktop",
            @"org.lumenstep.calendar.desktop", @"LumenCalendar.desktop",
            @"org.lumenstep.settings.desktop", @"SystemPreferences.desktop",
            nil];
    }
    return [map objectForKey:desktopID];
}

static BOOL filesShouldExcludeAppInfo(GAppInfo *app, NSSet *installedIDs)
{
    if (!app) return YES;
    const char *rawID = g_app_info_get_id(app);
    if (!rawID || !rawID[0]) return YES;
    NSString *appID = [NSString stringWithUTF8String:rawID];
    if ([appID isEqual:@"Cynthiune.desktop"] ||
        [appID isEqual:@"ViewPDF.desktop"] ||
        [appID isEqual:@"Zipper.desktop"]) {
        return YES;
    }
    NSString *replacement = filesStockReplacementDesktopID(appID);
    if (replacement && [installedIDs containsObject:replacement]) {
        return YES;
    }
    return NO;
}

static NSString *filesContentTypeForNode(FSNode *node)
{
    if (!filesAssociationsEnabled() || !node || [node isDirectory] || [node isLink] || [node isVirtualArchiveEntry]) return nil;
    NSString *path = [node path];
    if (![path length] || !isStrictlyInsideRoot(path)) return nil;
    NSString *ext = [[path pathExtension] lowercaseString];
    if ([ext isEqual:@"url"] && driveRoot(path)) return nil;
    // Known by name so it opens in Widgets even before the MIME database learns it.
    if ([ext isEqual:@"lumenwidget"]) return @"application/x-lumenstep-widget";

    NSString *result = nil;
    GFile *gf = g_file_new_for_path([path fileSystemRepresentation]);
    if (gf) {
        GFileInfo *info = g_file_query_info(
            gf,
            G_FILE_ATTRIBUTE_STANDARD_CONTENT_TYPE "," G_FILE_ATTRIBUTE_STANDARD_FAST_CONTENT_TYPE,
            G_FILE_QUERY_INFO_NONE,
            NULL,
            NULL
        );
        if (info) {
            const char *ct = g_file_info_get_content_type(info);
            if (!ct || !ct[0]) {
                ct = g_file_info_get_attribute_string(info, G_FILE_ATTRIBUTE_STANDARD_FAST_CONTENT_TYPE);
            }
            if (ct && ct[0]) result = [NSString stringWithUTF8String:ct];
            g_object_unref(info);
        }
        g_object_unref(gf);
    }
    if (![result length]) {
        gboolean uncertain = FALSE;
        gchar *guessed = g_content_type_guess([path fileSystemRepresentation], NULL, 0, &uncertain);
        if (guessed) {
            if (guessed[0]) result = [NSString stringWithUTF8String:guessed];
            g_free(guessed);
        }
    }
    if (![result length] || [result isEqual:@"inode/directory"]) return nil;
    return result;
}

static NSString *filesContentTypeDescription(NSString *contentType)
{
    if (![contentType length]) return @"file";
    gchar *desc = g_content_type_get_description([contentType UTF8String]);
    if (!desc) return contentType;
    NSString *str = [NSString stringWithUTF8String:desc];
    g_free(desc);
    return [str length] ? str : contentType;
}

static void filesAppendCandidateApp(
    GAppInfo *cand,
    GAppInfo *defApp,
    NSSet *installedIDs,
    NSMutableSet *seenIDs,
    NSMutableArray *entries,
    NSString **outDefaultID,
    NSString **outDefaultName)
{
    if (filesShouldExcludeAppInfo(cand, installedIDs)) return;
    const char *cid = g_app_info_get_id(cand);
    const char *cname = g_app_info_get_display_name(cand);
    if (!cid || !cid[0] || !cname || !cname[0]) return;
    NSString *idStr = [NSString stringWithUTF8String:cid];
    if ([seenIDs containsObject:idStr]) return;
    [seenIDs addObject:idStr];
    NSString *nameStr = [NSString stringWithUTF8String:cname];
    BOOL isDef = (defApp != NULL && g_app_info_equal(cand, defApp));
    NSDictionary *record = [NSDictionary dictionaryWithObjectsAndKeys:
        idStr, @"id",
        nameStr, @"name",
        [NSNumber numberWithBool:isDef], @"default",
        nil];
    if (isDef) {
        [entries insertObject:record atIndex:0];
        if (outDefaultID) *outDefaultID = idStr;
        if (outDefaultName) *outDefaultName = nameStr;
    } else {
        [entries addObject:record];
    }
}

static NSArray *filesHandlersForContentType(NSString *contentType, NSString **outDefaultID, NSString **outDefaultName)
{
    if (outDefaultID) *outDefaultID = nil;
    if (outDefaultName) *outDefaultName = nil;
    if (!filesAssociationsEnabled() || ![contentType length]) return [NSArray array];

    const char *ctype = [contentType UTF8String];
    GList *allInstalled = g_app_info_get_all();
    NSMutableSet *installedIDs = [NSMutableSet set];
    for (GList *it = allInstalled; it != NULL; it = it->next) {
        GAppInfo *a = (GAppInfo *)it->data;
        const char *aid = a ? g_app_info_get_id(a) : NULL;
        if (aid && aid[0] && g_app_info_should_show(a)) {
            [installedIDs addObject:[NSString stringWithUTF8String:aid]];
        }
    }

    GAppInfo *defApp = g_app_info_get_default_for_type(ctype, FALSE);
    if (defApp && filesShouldExcludeAppInfo(defApp, installedIDs)) {
        g_object_unref(defApp);
        defApp = NULL;
    }

    NSMutableArray *entries = [NSMutableArray array];
    NSMutableSet *seenIDs = [NSMutableSet set];

    if (defApp) {
        filesAppendCandidateApp(defApp, defApp, installedIDs, seenIDs, entries, outDefaultID, outDefaultName);
    }

    GList *forType = g_app_info_get_all_for_type(ctype);
    for (GList *it = forType; it != NULL; it = it->next) {
        filesAppendCandidateApp((GAppInfo *)it->data, defApp, installedIDs, seenIDs, entries, outDefaultID, outDefaultName);
    }
    g_list_free_full(forType, g_object_unref);

    for (GList *it = allInstalled; it != NULL; it = it->next) {
        GAppInfo *cand = (GAppInfo *)it->data;
        if (!cand || !g_app_info_should_show(cand)) continue;
        const char **supported = g_app_info_get_supported_types(cand);
        if (!supported) continue;
        for (int s = 0; supported[s] != NULL; s++) {
            if (strcmp(supported[s], ctype) == 0) {
                filesAppendCandidateApp(cand, defApp, installedIDs, seenIDs, entries, outDefaultID, outDefaultName);
                break;
            }
        }
    }

    if (defApp) g_object_unref(defApp);
    g_list_free_full(allInstalled, g_object_unref);
    return entries;
}

static GAppInfo *filesCopyAppInfoForDesktopID(NSString *desktopID)
{
    if (![desktopID length]) return NULL;
    const char *want = [desktopID UTF8String];
    GAppInfo *found = NULL;
    GList *all = g_app_info_get_all();
    for (GList *it = all; it != NULL; it = it->next) {
        GAppInfo *cand = (GAppInfo *)it->data;
        const char *cid = cand ? g_app_info_get_id(cand) : NULL;
        if (cid && strcmp(cid, want) == 0) {
            found = (GAppInfo *)g_object_ref(cand);
            break;
        }
    }
    g_list_free_full(all, g_object_unref);
    return found;
}

static BOOL filesLaunchPathWithDesktopID(NSString *path, NSString *desktopID)
{
    if (![path length] || ![desktopID length]) return NO;
    GAppInfo *app = filesCopyAppInfoForDesktopID(desktopID);
    if (!app) return NO;
    gchar *uri = g_filename_to_uri([path fileSystemRepresentation], NULL, NULL);
    if (!uri) {
        g_object_unref(app);
        return NO;
    }
    GList *uris = g_list_append(NULL, uri);
    GError *err = NULL;
    gboolean ok = g_app_info_launch_uris(app, uris, NULL, &err);
    if (err) g_error_free(err);
    g_list_free(uris);
    g_free(uri);
    g_object_unref(app);
    return ok ? YES : NO;
}

static BOOL filesSetDefaultDesktopIDForType(NSString *desktopID, NSString *contentType)
{
    if (![desktopID length] || ![contentType length]) return NO;
    GAppInfo *app = filesCopyAppInfoForDesktopID(desktopID);
    if (!app) return NO;
    GError *err = NULL;
    gboolean ok = g_app_info_set_as_default_for_type(app, [contentType UTF8String], &err);
    if (err) g_error_free(err);
    g_object_unref(app);
    return ok ? YES : NO;
}
