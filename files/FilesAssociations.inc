// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <gio/gio.h>
#import "../kit/LumenOpen.h"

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
    // lumen-open's stand-in for kinds no app opens is not an app to choose.
    if ([appID isEqual:@LMOpenerDesktopID]) return YES;
    NSString *replacement = filesStockReplacementDesktopID(appID);
    if (replacement && [installedIDs containsObject:replacement]) {
        return YES;
    }
    return NO;
}


// On a reader thread: what GIO says the file is, from its name and its first bytes.
static id filesContentTypeWork(NSString *path, id context, LMDiskAsk *ask)
{
    (void)context; (void)ask;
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
    return result;
}

static NSString *filesContentTypeForNode(FSNode *node)
{
    if (!filesAssociationsEnabled() || !node || [node isDirectory] || [node isLink] || [node isVirtualArchiveEntry]) return nil;
    NSString *path = [node path];
    if (![path length] || !isStrictlyInsideRoot(path)) return nil;
    NSString *ext = [[path pathExtension] lowercaseString];
    if ([ext isEqual:@"url"] && driveRoot(path)) return nil;
    // Known by name so it opens in Widgets even before the MIME database learns it.
    if ([ext isEqual:@"lumenfolio"]) return @"application/x-lumenstep-folio";
    if ([ext isEqual:@"lumenwidget"]) return @"application/x-lumenstep-widget";

    // Telling the kind reads the start of the file. While its disk has not
    // handed that over, the name is the best guess there is.
    LMDiskAsk *ask = [[LMDisk shared] ask:@"type" path:path context:nil work:filesContentTypeWork];
    NSString *result = [ask answer];
    if (![result length] && ![ask isFinished]) {
        gchar *guessed = g_content_type_guess([[path lastPathComponent] fileSystemRepresentation], NULL, 0, NULL);
        if (guessed && guessed[0]) result = [NSString stringWithUTF8String:guessed];
        g_free(guessed);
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

static BOOL filesAppAcceptsBatch(GAppInfo *app)
{
    // GIO can invoke a single-file Exec once per URI. Require a list field code.
    const char *command = g_app_info_get_commandline(app);
    gchar **arguments = NULL;
    if (!command || !g_shell_parse_argv(command, NULL, &arguments, NULL)) return NO;
    BOOL acceptsBatch = g_strv_contains((const gchar * const *)arguments, "%F") ||
                        g_strv_contains((const gchar * const *)arguments, "%U");
    g_strfreev(arguments);
    return acceptsBatch;
}

static void filesAppendCandidateApp(
    GAppInfo *cand,
    GAppInfo *defApp,
    NSSet *installedIDs,
    NSMutableSet *seenIDs,
    NSMutableArray *entries,
    BOOL requireBatch,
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
    if (requireBatch && !filesAppAcceptsBatch(cand)) return;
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

static NSArray *filesHandlersForType(NSString *contentType, BOOL requireBatch,
                                     NSString **outDefaultID, NSString **outDefaultName)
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
        filesAppendCandidateApp(defApp, defApp, installedIDs, seenIDs, entries, requireBatch, outDefaultID, outDefaultName);
    }

    GList *forType = g_app_info_get_all_for_type(ctype);
    for (GList *it = forType; it != NULL; it = it->next) {
        filesAppendCandidateApp((GAppInfo *)it->data, defApp, installedIDs, seenIDs, entries, requireBatch, outDefaultID, outDefaultName);
    }
    g_list_free_full(forType, g_object_unref);

    for (GList *it = allInstalled; it != NULL; it = it->next) {
        GAppInfo *cand = (GAppInfo *)it->data;
        if (!cand || !g_app_info_should_show(cand)) continue;
        const char **supported = g_app_info_get_supported_types(cand);
        if (!supported) continue;
        for (int s = 0; supported[s] != NULL; s++) {
            if (strcmp(supported[s], ctype) == 0) {
                filesAppendCandidateApp(cand, defApp, installedIDs, seenIDs, entries, requireBatch, outDefaultID, outDefaultName);
                break;
            }
        }
    }

    if (defApp) g_object_unref(defApp);
    g_list_free_full(allInstalled, g_object_unref);
    return entries;
}

static NSArray *filesHandlersForContentType(NSString *contentType, NSString **outDefaultID, NSString **outDefaultName)
{
    return filesHandlersForType(contentType, NO, outDefaultID, outDefaultName);
}

static BOOL filesAreBatchAudioNodes(NSArray *nodes)
{
    if (!installedSession() || [nodes count] < 2) return NO;
    static NSSet *extensions;
    if (!extensions) {
        extensions = [[NSSet alloc] initWithObjects:@"mp3", @"wav", @"flac", @"ogg", @"oga",
                      @"opus", @"aif", @"aiff", @"au", nil];
    }
    for (FSNode *node in nodes) {
        if (![node isPlain] || [node isVirtualArchiveEntry] ||
            ![extensions containsObject:[[[node path] pathExtension] lowercaseString]]) return NO;
    }
    return YES;
}

static NSArray *filesAudioBatchTypes(NSArray *nodes)
{
    if (!filesAreBatchAudioNodes(nodes)) return nil;
    NSMutableArray *types = [NSMutableArray array];
    for (FSNode *node in nodes) {
        NSString *path = [node path];
        // The file as it is now, not as its folder listed it: a link may have
        // taken its place. One whose disk has not said is left out as well.
        LMFSNode *now = [LMFSNode nodeWithPath:path];
        if (!isStrictlyInsideRoot(path) || ![now isPlain] ||
            isTrashDirectory([path stringByDeletingLastPathComponent])) return nil;
        NSString *type = filesContentTypeForNode(node);
        if (!type) return nil;
        const char *mime = [type UTF8String];
        if (!g_content_type_is_a(mime, "audio/mpeg") && !g_content_type_is_a(mime, "audio/vnd.wave") &&
            !g_content_type_is_a(mime, "audio/flac") && !g_content_type_is_a(mime, "audio/ogg") &&
            !g_content_type_is_a(mime, "audio/x-aiff") && !g_content_type_is_a(mime, "audio/basic")) return nil;
        if (![types containsObject:type]) [types addObject:type];
    }
    return types;
}

static NSArray *filesCommonBatchHandlers(NSArray *types, NSString **outDefaultID)
{
    if (outDefaultID) *outDefaultID = nil;
    NSMutableArray *common = nil;
    NSString *commonDefault = nil;
    for (NSString *type in types) {
        NSString *defaultID = nil;
        NSArray *handlers = filesHandlersForType(type, YES, &defaultID, NULL);
        if (!common) {
            common = [NSMutableArray arrayWithArray:handlers];
            commonDefault = defaultID;
        } else {
            NSSet *ids = [NSSet setWithArray:[handlers valueForKey:@"id"]];
            for (NSUInteger i = [common count]; i > 0; i--) {
                if (![ids containsObject:[[common objectAtIndex:i - 1] objectForKey:@"id"]]) {
                    [common removeObjectAtIndex:i - 1];
                }
            }
            if (![commonDefault isEqual:defaultID]) commonDefault = nil;
        }
        if (![common count]) return nil;
    }
    if (outDefaultID) *outDefaultID = commonDefault;
    return common;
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

static BOOL filesLaunchPathsWithDesktopID(NSArray *paths, NSString *desktopID)
{
    if (![paths count] || ![desktopID length]) return NO;
    GAppInfo *app = filesCopyAppInfoForDesktopID(desktopID);
    if (!app) return NO;
    if ([paths count] > 1 && !filesAppAcceptsBatch(app)) {
        g_object_unref(app);
        return NO;
    }
    GList *uris = NULL;
    for (NSString *path in paths) {
        gchar *uri = g_filename_to_uri([path fileSystemRepresentation], NULL, NULL);
        if (!uri) break;
        uris = g_list_prepend(uris, uri);
    }
    uris = g_list_reverse(uris);
    gboolean ok = g_list_length(uris) == [paths count] && g_app_info_launch_uris(app, uris, NULL, NULL);
    g_list_free_full(uris, g_free);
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
