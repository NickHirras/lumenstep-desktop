// SPDX-License-Identifier: GPL-2.0-or-later
// Exports `org.lumenstep.MCP` (`GetContext` and `Perform`) on session D-Bus
// under `org.lumenstep.projectcenter` so LumenAssistant (`Super+A`) and
// Desktop MCP (`lumen-mcp`) can inspect open workspaces, compiler diagnostics,
// dirty editors, and drive project/file navigation and builds live.
#import "Core.h"
#include <gio/gio.h>
#include <string.h>
#include <unistd.h>

static const char * const kLPCMCPBusName = "org.lumenstep.projectcenter";
static const char * const kLPCMCPPath = "/org/lumenstep/projectcenter";
static const char * const kLPCMCPAliasPath = "/org/lumenstep/Application";

static const char * const kLPCMCPXML =
    "<node><interface name='org.lumenstep.MCP'>"
    "<method name='GetContext'><arg type='s' name='json' direction='out'/></method>"
    "<method name='Perform'><arg type='s' name='operation' direction='in'/>"
    "<arg type='s' name='args_json' direction='in'/>"
    "<arg type='s' name='json' direction='out'/></method>"
    "</interface></node>";

static GDBusConnection *mcpBus;
static guint mcpNameOwner;
static guint mcpObjectId;
static guint mcpAliasObjectId;
static NSTimer *mcpPumpTimer;

static BOOL lpcMCPSessionLocked(void) {
    const char *runtime = getenv("LUMEN_RUN");
    if (!runtime || !*runtime) runtime = getenv("XDG_RUNTIME_DIR");
    if (!runtime || !*runtime) return NO;
    char lockPath[1024];
    snprintf(lockPath, sizeof(lockPath), "%s/locked", runtime);
    return access(lockPath, F_OK) == 0;
}

static BOOL lpcMCPCallerSameUser(GDBusConnection *bus, const gchar *sender) {
    if (!bus || !sender || !*sender) return NO;
    GVariant *res = g_dbus_connection_call_sync(
        bus,
        "org.freedesktop.DBus",
        "/org/freedesktop/DBus",
        "org.freedesktop.DBus",
        "GetConnectionUnixUser",
        g_variant_new("(s)", sender),
        G_VARIANT_TYPE("(u)"),
        G_DBUS_CALL_FLAGS_NONE,
        1000,
        NULL,
        NULL);
    if (!res) return NO;
    guint32 uid = (guint32)-1;
    g_variant_get(res, "(u)", &uid);
    g_variant_unref(res);
    return uid == (guint32)getuid();
}

static NSString *lpcMCPPhaseString(Phase ph) {
    switch (ph) {
        case PhaseBuilding: return @"building";
        case PhaseCleaning: return @"cleaning";
        case PhaseRunning: return @"running";
        case PhaseDebugging: return @"debugging";
        case PhaseIdle:
        default: return @"idle";
    }
}

static NSString *lpcMCPIssueLevelString(int level) {
    switch (level) {
        case 0: return @"error";
        case 1: return @"warning";
        case 2: return @"note";
        default: return @"info";
    }
}

static NSString *lpcNormalizeProjectPath(NSString *rawPath) {
    if (![rawPath isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [rawPath stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![trimmed length]) return nil;
    NSString *path = [trimmed stringByExpandingTildeInPath];
    while ([path hasSuffix:@"/"] && [path length] > 1) {
        path = [path substringToIndex:[path length] - 1];
    }
    if ([[path lastPathComponent] isEqualToString:@"PC.project"]) {
        path = [path stringByDeletingLastPathComponent];
    }
    if ([[path pathExtension] isEqualToString:@"pcproj"] || [[path pathExtension] isEqualToString:@"app"]) {
        path = [path stringByDeletingLastPathComponent];
    }
    return [path stringByStandardizingPath];
}

static NSComparisonResult lpcCompareProjects(id a, id b, void *ctx) {
    (void)ctx;
    NSString *pa = [(PCProject *)a projectPath] ?: @"";
    NSString *pb = [(PCProject *)b projectPath] ?: @"";
    return [pa compare:pb];
}

static NSArray *lpcLoadedRootProjects(void) {
    NSDictionary *loaded = [LPCManager() loadedProjects];
    NSMutableArray *roots = [NSMutableArray array];
    for (PCProject *item in [loaded allValues]) {
        PCProject *root = item;
        while ([root isSubproject] && [root superProject]) {
            root = [root superProject];
        }
        if (root && ![roots containsObject:root]) {
            [roots addObject:root];
        }
    }
    [roots sortUsingFunction:lpcCompareProjects context:NULL];
    return roots;
}

static LPCWorkspace *lpcActiveOrPrimaryWorkspace(NSArray *projects) {
    LPCWorkspace *active = [LPCWorkspace current];
    if (active) return active;
    NSWindow *focusWin = [NSApp keyWindow] ?: [NSApp mainWindow];
    if (focusWin) {
        for (PCProject *proj in projects) {
            LPCWorkspace *space = [LPCWorkspace workspaceForProject:proj];
            if (space && [space window] == focusWin) return space;
        }
    }
    if ([projects count] > 0) {
        return [LPCWorkspace workspaceForProject:[projects objectAtIndex:0]];
    }
    return nil;
}

static PCProject *lpcFindLoadedProjectAtPath(NSString *normPath) {
    if (![normPath length]) return nil;
    for (PCProject *proj in lpcLoadedRootProjects()) {
        NSString *pp = [[proj projectPath] stringByStandardizingPath];
        if ([pp isEqualToString:normPath]) return proj;
    }
    return nil;
}

static NSArray *lpcDirtyFilesForProject(PCProject *proj) {
    NSMutableArray *dirty = [NSMutableArray array];
    PCProjectEditor *edMgr = [proj projectEditor];
    for (id<CodeEditor> ed in [edMgr allEditors]) {
        if ([ed isEdited]) {
            NSString *p = [ed path];
            if ([p length] && ![dirty containsObject:p]) {
                [dirty addObject:p];
            }
        }
    }
    return dirty;
}

// List the interfaces in Resources and its localized folders, relative to the project.
static NSArray *lpcGormFilesForProject(PCProject *proj) {
    NSString *root = [proj projectPath];
    NSMutableArray *found = [NSMutableArray array];
    if (![root length]) return found;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *folders = [NSMutableArray arrayWithObject:@"Resources"];
    for (NSUInteger i = 0; i < [folders count] && [found count] < 64; i++) {
        NSString *folder = [folders objectAtIndex:i];
        NSArray *entries = [[fm directoryContentsAtPath:[root stringByAppendingPathComponent:folder]]
            sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *entry in entries) {
            NSString *relative = [folder stringByAppendingPathComponent:entry];
            BOOL localized = i == 0 && [[entry pathExtension] isEqualToString:@"lproj"];
            if (!localized && ![[entry pathExtension] isEqualToString:@"gorm"]) continue;
            NSDictionary *attrs = [fm fileAttributesAtPath:[root stringByAppendingPathComponent:relative]
                                              traverseLink:NO];
            if (![[attrs fileType] isEqualToString:NSFileTypeDirectory]) continue;
            [localized ? folders : found addObject:relative];
        }
    }
    return found;
}

static NSArray *lpcSerializeIssues(NSArray *issues) {
    NSMutableArray *out = [NSMutableArray array];
    for (LPCIssue *iss in issues) {
        if (!iss || iss->level > 2) continue;
        NSString *lvl = lpcMCPIssueLevelString(iss->level);
        NSString *ipath = iss->path ?: @"";
        [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            ipath, @"path",
            ([ipath length] ? [ipath lastPathComponent] : @""), @"file",
            [NSNumber numberWithInteger:iss->line], @"line",
            [NSNumber numberWithInteger:iss->column], @"column",
            lvl, @"level",
            lvl, @"severity",
            (iss->message ?: @""), @"message",
            nil]];
    }
    return out;
}

static void lpcFlushPendingRestore(LPCWorkspace *space) {
    if (!space) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:space selector:@selector(restoreFiles) object:nil];
    if (![[space files] count]) {
        [space restoreFiles];
    }
}

static void lpcRaiseWorkspace(LPCWorkspace *space) {
    if (!space) return;
    [space restoreProject:nil];
    NSWindow *win = [space window];
    if (win) {
        if ([win isMiniaturized]) [win deminiaturize:nil];
        [win makeKeyAndOrderFront:nil];
    }
    [NSApp activateIgnoringOtherApps:YES];
}

static NSString *lpcEnclosingProjectDirForFile(NSString *filePath) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [[filePath stringByStandardizingPath] stringByDeletingLastPathComponent];
    for (int depth = 0; depth < 5 && [dir length] > 1; depth++) {
        for (NSString *entry in [fm directoryContentsAtPath:dir]) {
            if ([[entry pathExtension] isEqualToString:@"pcproj"]) {
                NSString *manifest = [[dir stringByAppendingPathComponent:entry]
                    stringByAppendingPathComponent:@"PC.project"];
                if ([fm fileExistsAtPath:manifest]) return dir;
            }
        }
        NSString *parent = [dir stringByDeletingLastPathComponent];
        if ([parent isEqualToString:dir]) break;
        dir = parent;
    }
    return nil;
}

NSDictionary *LPCMCPGetContext(void) {
    NSArray *projects = lpcLoadedRootProjects();
    LPCWorkspace *activeSpace = lpcActiveOrPrimaryWorkspace(projects);
    PCProject *activeProj = [activeSpace project];

    NSMutableArray *projectPaths = [NSMutableArray array];
    NSMutableArray *allDirty = [NSMutableArray array];
    NSMutableArray *projectSummaries = [NSMutableArray array];

    for (PCProject *proj in projects) {
        NSString *pp = [proj projectPath] ?: @"";
        if ([pp length]) [projectPaths addObject:pp];
        NSArray *pDirty = lpcDirtyFilesForProject(proj);
        for (NSString *df in pDirty) {
            if (![allDirty containsObject:df]) [allDirty addObject:df];
        }
        LPCWorkspace *ws = [LPCWorkspace workspaceForProject:proj];
        Phase wsPhase = ws ? [ws phase] : PhaseIdle;
        NSString *wsStatus = (ws ? (NSString *)LPCGet(ws, "status") : nil) ?: @"Ready";
        [projectSummaries addObject:[NSDictionary dictionaryWithObjectsAndKeys:
            ([proj projectName] ?: @""), @"name",
            pp, @"path",
            (ws ? ([ws activePath] ?: @"") : @""), @"active_file",
            (ws ? ([ws files] ?: [NSArray array]) : [NSArray array]), @"open_files",
            lpcGormFilesForProject(proj), @"gorm_files",
            pDirty, @"dirty_files",
            lpcMCPPhaseString(wsPhase), @"phase",
            wsStatus, @"status",
            [NSNumber numberWithInteger:(ws ? [ws errorCount] : 0)], @"error_count",
            [NSNumber numberWithInteger:(ws ? [ws warningCount] : 0)], @"warning_count",
            lpcSerializeIssues(ws ? [ws issues] : nil), @"issues",
            nil]];
    }

    Phase ph = activeSpace ? [activeSpace phase] : PhaseIdle;
    BOOL isBuilding = (ph == PhaseBuilding || ph == PhaseCleaning);
    BOOL isRunning = (ph == PhaseRunning || ph == PhaseDebugging);
    NSString *statusText = (activeSpace ? (NSString *)LPCGet(activeSpace, "status") : nil)
        ?: ([projects count] ? @"Ready" : @"Welcome");
    NSString *activeFile = activeSpace ? ([activeSpace activePath] ?: @"") : @"";

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], @"ok",
        [NSNumber numberWithBool:YES], @"running",
        [NSString stringWithUTF8String:kLPCMCPBusName], @"app_id",
        [NSNumber numberWithInt:(int)getpid()], @"pid",
        projectPaths, @"project_paths",
        (activeProj ? ([activeProj projectPath] ?: @"") : @""), @"active_project_path",
        (activeProj ? ([activeProj projectName] ?: @"") : @""), @"active_project_name",
        activeFile, @"active_file",
        activeFile, @"active_tab_path",
        (activeSpace ? ([activeSpace files] ?: [NSArray array]) : [NSArray array]), @"open_files",
        lpcGormFilesForProject(activeProj), @"gorm_files",
        allDirty, @"dirty_files",
        lpcMCPPhaseString(ph), @"phase",
        [NSNumber numberWithBool:isBuilding], @"building",
        [NSNumber numberWithBool:isRunning], @"app_running",
        statusText, @"status",
        [NSNumber numberWithInteger:(activeSpace ? [activeSpace errorCount] : 0)], @"error_count",
        [NSNumber numberWithInteger:(activeSpace ? [activeSpace warningCount] : 0)], @"warning_count",
        lpcSerializeIssues(activeSpace ? [activeSpace issues] : nil), @"issues",
        projectSummaries, @"projects",
        nil];
}

NSDictionary *LPCMCPPerform(NSString *operation, NSDictionary *arguments) {
    NSString *op = [operation isKindOfClass:[NSString class]] ? operation : @"";
    NSDictionary *args = [arguments isKindOfClass:[NSDictionary class]] ? arguments : [NSDictionary dictionary];
    NSFileManager *fm = [NSFileManager defaultManager];

    if ([op isEqualToString:@"open_project"]) {
        NSString *projPath = lpcNormalizeProjectPath([args objectForKey:@"path"]);
        BOOL isDir = NO;
        if (![projPath length] || ![fm fileExistsAtPath:projPath isDirectory:&isDir] || !isDir) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"Project directory does not exist.", @"error",
                nil];
        }
        PCProject *proj = lpcFindLoadedProjectAtPath(projPath);
        if (!proj) {
            if (![LPCWelcome openProjectAt:projPath]) {
                return [NSDictionary dictionaryWithObjectsAndKeys:
                    [NSNumber numberWithBool:NO], @"ok",
                    @"ProjectCenter could not open the project manifest.", @"error",
                    nil];
            }
            proj = lpcFindLoadedProjectAtPath(projPath);
        }
        if (proj) [LPCManager() setActiveProject:proj];
        LPCWorkspace *space = [LPCWorkspace workspaceForProject:proj];
        lpcFlushPendingRestore(space);
        lpcRaiseWorkspace(space);

        NSString *optFile = [[args objectForKey:@"file"] isKindOfClass:[NSString class]]
            ? [[args objectForKey:@"file"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        if ([optFile length] && space) {
            NSString *fullFile = [optFile isAbsolutePath]
                ? [optFile stringByStandardizingPath]
                : [projPath stringByAppendingPathComponent:optFile];
            NSInteger ln = [[args objectForKey:@"line"] respondsToSelector:@selector(integerValue)]
                ? [[args objectForKey:@"line"] integerValue] : 0;
            NSInteger col = [[args objectForKey:@"column"] respondsToSelector:@selector(integerValue)]
                ? [[args objectForKey:@"column"] integerValue] : 1;
            if ([fm fileExistsAtPath:fullFile]) {
                [space openPath:fullFile line:ln column:MAX(1, col)];
            }
        }

        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:(proj != nil)], @"ok",
            ([proj projectPath] ?: projPath), @"project_path",
            ([proj projectName] ?: [projPath lastPathComponent]), @"project_name",
            (space ? ([space activePath] ?: @"") : @""), @"active_file",
            nil];
    }

    if ([op isEqualToString:@"open_file_line"]) {
        id rawFileObj = [args objectForKey:@"path"] ?: [args objectForKey:@"file"];
        NSString *rawFile = [rawFileObj isKindOfClass:[NSString class]]
            ? [rawFileObj stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @"";
        if (![rawFile length]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"path is required for open_file_line.", @"error",
                nil];
        }

        NSArray *projects = lpcLoadedRootProjects();
        LPCWorkspace *space = lpcActiveOrPrimaryWorkspace(projects);
        NSString *filePath = [rawFile stringByExpandingTildeInPath];
        if (![filePath isAbsolutePath] && space && [space project]) {
            filePath = [[[space project] projectPath] stringByAppendingPathComponent:filePath];
        }
        filePath = [filePath stringByStandardizingPath];

        BOOL isDir = NO;
        if (![fm fileExistsAtPath:filePath isDirectory:&isDir] || isDir) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"Source file does not exist.", @"error",
                nil];
        }

        LPCWorkspace *owningSpace = nil;
        for (PCProject *p in projects) {
            NSString *prefix = [[[p projectPath] stringByStandardizingPath] stringByAppendingString:@"/"];
            if ([filePath hasPrefix:prefix]) {
                owningSpace = [LPCWorkspace workspaceForProject:p];
                [LPCManager() setActiveProject:p];
                break;
            }
        }
        if (!owningSpace) {
            NSString *enclosing = lpcEnclosingProjectDirForFile(filePath);
            if ([enclosing length] && [LPCWelcome openProjectAt:enclosing]) {
                PCProject *opened = lpcFindLoadedProjectAtPath(enclosing);
                if (opened) {
                    [LPCManager() setActiveProject:opened];
                    owningSpace = [LPCWorkspace workspaceForProject:opened];
                }
            }
        }
        if (!owningSpace) owningSpace = space;
        if (!owningSpace) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No open project workspace matches this file.", @"error",
                nil];
        }

        NSInteger line = [[args objectForKey:@"line"] respondsToSelector:@selector(integerValue)]
            ? [[args objectForKey:@"line"] integerValue] : 1;
        NSInteger col = [[args objectForKey:@"column"] respondsToSelector:@selector(integerValue)]
            ? [[args objectForKey:@"column"] integerValue] : 1;

        lpcFlushPendingRestore(owningSpace);
        lpcRaiseWorkspace(owningSpace);
        [owningSpace openPath:filePath line:line column:MAX(1, col)];

        PCProject *proj = [owningSpace project];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            (proj ? ([proj projectPath] ?: @"") : @""), @"project_path",
            (proj ? ([proj projectName] ?: @"") : @""), @"project_name",
            filePath, @"path",
            ([owningSpace activePath] ?: filePath), @"active_file",
            [NSNumber numberWithInteger:line], @"line",
            [NSNumber numberWithInteger:MAX(1, col)], @"column",
            nil];
    }

    if ([op isEqualToString:@"build"]) {
        LPCWorkspace *space = nil;
        NSString *optPath = lpcNormalizeProjectPath([args objectForKey:@"path"]);
        if ([optPath length]) {
            PCProject *proj = lpcFindLoadedProjectAtPath(optPath);
            if (!proj && [LPCWelcome openProjectAt:optPath]) {
                proj = lpcFindLoadedProjectAtPath(optPath);
            }
            if (proj) {
                [LPCManager() setActiveProject:proj];
                space = [LPCWorkspace workspaceForProject:proj];
                lpcFlushPendingRestore(space);
            }
        } else {
            space = lpcActiveOrPrimaryWorkspace(lpcLoadedRootProjects());
        }

        if (!space || ![space project]) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                @"No project is currently open in ProjectCenter.", @"error",
                nil];
        }
        if ([space phase] != PhaseIdle) {
            return [NSDictionary dictionaryWithObjectsAndKeys:
                [NSNumber numberWithBool:NO], @"ok",
                lpcMCPPhaseString([space phase]), @"phase",
                @"ProjectCenter is busy with an active task.", @"error",
                nil];
        }

        lpcRaiseWorkspace(space);
        [space build:space];
        PCProject *proj = [space project];
        return [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:YES], @"ok",
            [NSNumber numberWithBool:YES], @"started",
            ([proj projectPath] ?: @""), @"project_path",
            ([proj projectName] ?: @""), @"project_name",
            lpcMCPPhaseString([space phase]), @"phase",
            nil];
    }

    return [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:NO], @"ok",
        [NSString stringWithFormat:@"Unknown ProjectCenter MCP operation: %@", op], @"error",
        nil];
}

static NSString *lpcMCPJSON(NSDictionary *dict) {
    NSDictionary *safe = [dict isKindOfClass:[NSDictionary class]]
        ? dict
        : [NSDictionary dictionaryWithObjectsAndKeys:
            [NSNumber numberWithBool:NO], @"ok",
            @"Invalid response.", @"error",
            nil];
    NSData *data = [NSJSONSerialization dataWithJSONObject:safe options:0 error:NULL];
    if (!data || ![data length]) return @"{\"ok\":false,\"error\":\"Serialization failed.\"}";
    return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] ?: @"{\"ok\":false}";
}

static void handleProjectCenterMCPCall(
    GDBusConnection *bus,
    const gchar *sender,
    const gchar *path,
    const gchar *interface,
    const gchar *method,
    GVariant *args,
    GDBusMethodInvocation *reply,
    gpointer userData)
{
    (void)path;
    (void)interface;
    (void)userData;

    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    if (lpcMCPSessionLocked()) {
        g_dbus_method_invocation_return_value(
            reply,
            g_variant_new("(s)", "{\"ok\":false,\"error\":\"Session is locked.\"}"));
        [pool release];
        return;
    }
    if (!lpcMCPCallerSameUser(bus, sender)) {
        g_dbus_method_invocation_return_value(
            reply,
            g_variant_new("(s)", "{\"ok\":false,\"error\":\"Unauthorized caller.\"}"));
        [pool release];
        return;
    }

    if (!strcmp(method, "GetContext")) {
        NSString *json = lpcMCPJSON(LPCMCPGetContext());
        g_dbus_method_invocation_return_value(reply, g_variant_new("(s)", [json UTF8String]));
        [pool release];
        return;
    }

    if (!strcmp(method, "Perform")) {
        const gchar *opCStr = NULL;
        const gchar *argsCStr = NULL;
        g_variant_get(args, "(&s&s)", &opCStr, &argsCStr);
        NSString *op = opCStr ? [NSString stringWithUTF8String:opCStr] : @"";
        NSDictionary *parsedArgs = [NSDictionary dictionary];
        if (argsCStr && *argsCStr) {
            NSData *raw = [NSData dataWithBytes:argsCStr length:strlen(argsCStr)];
            id obj = [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]]) parsedArgs = obj;
        }
        NSString *json = lpcMCPJSON(LPCMCPPerform(op, parsedArgs));
        g_dbus_method_invocation_return_value(reply, g_variant_new("(s)", [json UTF8String]));
        [pool release];
        return;
    }

    g_dbus_method_invocation_return_value(
        reply,
        g_variant_new("(s)", "{\"ok\":false,\"error\":\"Unknown method.\"}"));
    [pool release];
}

@interface LPCMCPPump : NSObject
+ (void)tick:(NSTimer *)timer;
@end

@implementation LPCMCPPump
+ (void)tick:(NSTimer *)timer {
    (void)timer;
    for (int n = 0; n < 32 && g_main_context_iteration(NULL, FALSE); n++) {}
}
@end

void LPCStartMCP(void) {
    if (mcpBus) return;
    const char *envID = getenv("LUMEN_APP_ID");
    if (NSClassFromString(@"LumenMenus") && envID && !strcmp(envID, kLPCMCPBusName)) {
        // LumenMenus.bundle already exports org.lumenstep.MCP for LUMEN_APP_ID
        // and forwards directly to PCAppController's lumenMCPContext / lumenMCPPerform:arguments:.
        return;
    }

    mcpBus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!mcpBus) return;

    static const GDBusInterfaceVTable mcpVtable = {
        .method_call = handleProjectCenterMCPCall
    };
    GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(kLPCMCPXML, NULL);
    if (!node) {
        g_object_unref(mcpBus);
        mcpBus = NULL;
        return;
    }

    mcpObjectId = g_dbus_connection_register_object(
        mcpBus, kLPCMCPPath, node->interfaces[0], &mcpVtable, NULL, NULL, NULL);
    mcpAliasObjectId = g_dbus_connection_register_object(
        mcpBus, kLPCMCPAliasPath, node->interfaces[0], &mcpVtable, NULL, NULL, NULL);
    g_dbus_node_info_unref(node);

    if (mcpObjectId) {
        mcpNameOwner = g_bus_own_name_on_connection(
            mcpBus,
            kLPCMCPBusName,
            G_BUS_NAME_OWNER_FLAGS_DO_NOT_QUEUE,
            NULL,
            NULL,
            NULL,
            NULL);
        g_dbus_connection_flush_sync(mcpBus, NULL, NULL);
    }

    // The menu bridge hands on what arrives for GLib as it arrives.
    if (NSClassFromString(@"LumenMenus")) return;
    mcpPumpTimer = [[NSTimer timerWithTimeInterval:0.04
                                            target:[LPCMCPPump class]
                                          selector:@selector(tick:)
                                          userInfo:nil
                                           repeats:YES] retain];
    NSRunLoop *loop = [NSRunLoop currentRunLoop];
    [loop addTimer:mcpPumpTimer forMode:NSDefaultRunLoopMode];
    [loop addTimer:mcpPumpTimer forMode:NSEventTrackingRunLoopMode];
    [loop addTimer:mcpPumpTimer forMode:NSModalPanelRunLoopMode];
}

void LPCStopMCP(void) {
    if (mcpPumpTimer) {
        [mcpPumpTimer invalidate];
        [mcpPumpTimer release];
        mcpPumpTimer = nil;
    }
    if (!mcpBus) return;
    if (mcpNameOwner) {
        g_bus_unown_name(mcpNameOwner);
        mcpNameOwner = 0;
    }
    if (mcpObjectId) {
        g_dbus_connection_unregister_object(mcpBus, mcpObjectId);
        mcpObjectId = 0;
    }
    if (mcpAliasObjectId) {
        g_dbus_connection_unregister_object(mcpBus, mcpAliasObjectId);
        mcpAliasObjectId = 0;
    }
    g_dbus_connection_flush_sync(mcpBus, NULL, NULL);
    g_object_unref(mcpBus);
    mcpBus = NULL;
}
