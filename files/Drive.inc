// SPDX-License-Identifier: GPL-2.0-or-later
// GVfs presents stable remote IDs through FUSE. Resolve display labels with GIO
// while keeping every navigation and file operation bound to its real path.
#import <gio/gio.h>

static NSDictionary *driveRoots;
static NSMutableDictionary *driveNames;

static NSString *driveRoot(NSString *path)
{
    NSString *arcFile = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, NULL)) path = arcFile;
    for (NSDictionary *mount in [driveRoots allValues]) {
        NSString *root=[mount objectForKey:@"path"];
        if ([path isEqual:root] || [path hasPrefix:[root stringByAppendingString:@"/"]]) return root;
    }
    return nil;
}

static BOOL updateDriveRoots(void)
{
    if (!installedSession() || !getenv("LUMEN_RUN")) return NO;
    NSString *file=[NSString stringWithFormat:@"%s/drives.json",getenv("LUMEN_RUN")];
    NSData *data=[NSData dataWithContentsOfFile:file];
    id entries=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![entries isKindOfClass:[NSDictionary class]]) entries=[NSDictionary dictionary];
    if ([entries isEqual:driveRoots]) return NO;
    [driveRoots release]; driveRoots=[entries copy];
    [driveNames release]; driveNames=[[NSMutableDictionary alloc] init];
    for (NSString *label in driveRoots)
        [driveNames setObject:label forKey:[[driveRoots objectForKey:label] objectForKey:@"path"]];
    return YES;
}

// Attached volumes are ordinary local filesystems. The shell names them and
// says how each is released. Files chooses the command itself.
static NSDictionary *volumeRoots;

static BOOL updateVolumeRoots(void)
{
    if (!installedSession() || !getenv("LUMEN_RUN")) return NO;
    NSString *file=[NSString stringWithFormat:@"%s/volumes.json",getenv("LUMEN_RUN")];
    NSData *data=[NSData dataWithContentsOfFile:file];
    id entries=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    NSMutableDictionary *next=[NSMutableDictionary dictionary];
    if ([entries isKindOfClass:[NSDictionary class]]) for (NSString *label in entries) {
        NSDictionary *mount=[entries objectForKey:label];
        if (![mount isKindOfClass:[NSDictionary class]] || [driveRoots objectForKey:label]) continue;
        NSString *path=[mount objectForKey:@"path"];
        if ([path isKindOfClass:[NSString class]] && [path isAbsolutePath] && [path length]>1)
            [next setObject:mount forKey:label];
    }
    if ([next isEqual:volumeRoots] || (!volumeRoots && ![next count])) return NO;
    [volumeRoots release]; volumeRoots=[next copy];
    return YES;
}

static NSString *volumeName(NSString *path)
{
    NSString *arcFile = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, NULL)) path = arcFile;
    for (NSString *label in volumeRoots) {
        NSString *root=[[volumeRoots objectForKey:label] objectForKey:@"path"];
        if ([path isEqual:root] || [path hasPrefix:[root stringByAppendingString:@"/"]]) return label;
    }
    return nil;
}

static BOOL networkVolume(NSString *label)
{
    return [[[volumeRoots objectForKey:label] objectForKey:@"network"] isKindOfClass:[NSString class]];
}

static NSString *networkRoot(NSString *path)
{
    NSString *name = volumeName(path);
    return networkVolume(name) ? [[volumeRoots objectForKey:name] objectForKey:@"path"] : nil;
}

static NSString *remoteRoot(NSString *path)
{
    return driveRoot(path) ?: networkRoot(path);
}

// Pure in-memory lookup for LumenStep-managed rclone Google Drive mounts.
// Never touches the filesystem or FUSE mount.
static BOOL rcloneDriveInfo(NSString *path, NSString **outLabel, NSString **outAccount,
                            NSString **outRoot, NSString **outRelPath)
{
    if (![path length] || LMArchiveIsVirtualPath(path) || !driveRoots) return NO;
    for (NSString *label in driveRoots) {
        NSDictionary *mount = [driveRoots objectForKey:label];
        if (![mount isKindOfClass:[NSDictionary class]]) continue;
        if (![[mount objectForKey:@"provider"] isEqual:@"rclone"]) continue;
        NSString *root = [mount objectForKey:@"path"];
        if (![root isKindOfClass:[NSString class]] || ![root length]) continue;
        while ([root length] > 1 && [root hasSuffix:@"/"]) {
            root = [root substringToIndex:[root length] - 1];
        }
        BOOL exact = [path isEqual:root];
        NSString *prefix = [root isEqual:@"/"] ? root : [root stringByAppendingString:@"/"];
        if (!exact && ![path hasPrefix:prefix]) continue;
        if (outLabel) *outLabel = label;
        if (outRoot) *outRoot = root;
        if (outRelPath) *outRelPath = exact ? @"" : [path substringFromIndex:[prefix length]];
        if (outAccount) {
            NSString *account = [mount objectForKey:@"account"];
            if (![account isKindOfClass:[NSString class]] || ![account length]) {
                NSString *pfx = @"Google Drive · ";
                account = [label hasPrefix:pfx] ? [label substringFromIndex:[pfx length]] : label;
            }
            *outAccount = account;
        }
        return YES;
    }
    return NO;
}

static BOOL isRcloneDrivePath(NSString *path)
{
    return rcloneDriveInfo(path, NULL, NULL, NULL, NULL);
}

// The image file a volume was opened from, or nil for a real drive.
static NSString *volumeImage(NSString *label)
{
    NSString *image=[[volumeRoots objectForKey:label] objectForKey:@"image"];
    return [image isKindOfClass:[NSString class]] && [image length] ? image : nil;
}

// Arguments for gio(1), or nil when the shell described no supported release.
static NSArray *volumeReleaseArguments(NSString *label)
{
    NSDictionary *mount=[volumeRoots objectForKey:label];
    NSString *action=[mount objectForKey:@"action"], *device=[mount objectForKey:@"device"];
    if (![action isKindOfClass:[NSString class]]) return nil;
    // NSURL asks the disk whether a path is a folder, and this drive may be slow
    // to answer. A mounted place is one, so its address ends in a slash as before.
    gchar *address=g_filename_to_uri([[mount objectForKey:@"path"] fileSystemRepresentation],NULL,NULL);
    NSString *uri=address ? [NSString stringWithUTF8String:address] : nil;
    g_free(address);
    if (!uri) return nil;
    if (![uri hasSuffix:@"/"]) uri=[uri stringByAppendingString:@"/"];
    if ([action isEqual:@"stop"] && [device isKindOfClass:[NSString class]] && [device hasPrefix:@"/dev/"])
        return [NSArray arrayWithObjects:@"mount",@"--stop",device,nil];
    if ([action isEqual:@"eject"]) return [NSArray arrayWithObjects:@"mount",@"--eject",uri,nil];
    if ([action isEqual:@"unmount"]) return [NSArray arrayWithObjects:@"mount",@"--unmount",uri,nil];
    return nil;
}

static void loadDriveNames(NSString *path)
{
    if (LMArchiveIsVirtualPath(path)) return;
    NSString *root=driveRoot(path);
    if (!root) return;
    for (NSDictionary *mount in [driveRoots allValues]) {
        if (![[mount objectForKey:@"path"] isEqual:root]) continue;
        // FUSE already exposes regular names for rclone. A second directory
        // enumeration through GIO doubles the work on a large remote folder.
        if ([[mount objectForKey:@"provider"] isEqual:@"rclone"]) return;
        GFile *base=g_file_new_for_uri([[mount objectForKey:@"uri"] UTF8String]);
        GFile *dir=[root isEqual:path] ? g_object_ref(base) :
            g_file_resolve_relative_path(base,[[path substringFromIndex:[root length]+1] UTF8String]);
        GFileEnumerator *list=g_file_enumerate_children(dir,"standard::name,standard::display-name",
            G_FILE_QUERY_INFO_NOFOLLOW_SYMLINKS,NULL,NULL);
        if (list) {
            GFileInfo *item;
            while ((item=g_file_enumerator_next_file(list,NULL,NULL))) {
                const char *name=g_file_info_get_name(item), *display=g_file_info_get_display_name(item);
                if (name && display && g_utf8_validate(name,-1,NULL)) {
                    NSString *label=[NSString stringWithUTF8String:display];
                    if ([label length] && [label isEqual:[label lastPathComponent]] &&
                        ![label isEqual:@"."] && ![label isEqual:@".."])
                        [driveNames setObject:label forKey:[path stringByAppendingPathComponent:
                            [NSString stringWithUTF8String:name]]];
                }
                g_object_unref(item);
            }
            g_object_unref(list);
        }
        g_object_unref(dir); g_object_unref(base);
    }
}

static NSString *displayPathName(NSString *path)
{
    NSString *arcFile = nil, *arcInner = nil;
    if (LMArchiveParseVirtualPath(path, &arcFile, &arcInner)) {
        if ([arcInner length]) return [arcInner lastPathComponent];
        return [driveNames objectForKey:arcFile] ?: [arcFile lastPathComponent];
    }
    if ([path isEqual:networkRoot(path)]) return volumeName(path);
    return [driveNames objectForKey:path] ?: [path lastPathComponent];
}

static NSString *displayNodeName(FSNode *item)
{
    return [driveNames objectForKey:[item path]] ?: [item shownName];
}

// rclone exports native Google documents as Internet shortcuts. Only open
// recognized Google HTTPS URLs, never commands from a remote file.
static NSURL *driveDocumentURL(NSString *path)
{
    if (!driveRoot(path) || ![[[path pathExtension] lowercaseString] isEqual:@"url"]) return nil;
    NSFileHandle *handle=[NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return nil;
    NSData *bytes=nil;
    @try { bytes=[handle readDataOfLength:8193]; }
    @catch (NSException *error) { return nil; }
    @finally { [handle closeFile]; }
    if ([bytes length]>8192) return nil;
    NSString *text=[[[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] autorelease];
    for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if (![line hasPrefix:@"URL="]) continue;
        NSString *link=[line substringFromIndex:4];
        if (![link hasPrefix:@"https://docs.google.com/"] && ![link hasPrefix:@"https://drive.google.com/"]) return nil;
        return [NSURL URLWithString:link];
    }
    return nil;
}
