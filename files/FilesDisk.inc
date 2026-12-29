// SPDX-License-Identifier: GPL-2.0-or-later
// Disk images and the drives they are written to or made from. UDisks finds
// drives, asks for a password when one is needed and hands over an open
// descriptor. For an account that needs none, open-drive does that last part
// through as-root. Nothing in Files itself runs as root, and nothing here draws.
//
// A drive is described once, when the user picks it. Before any byte is
// written it is looked up again and has to be the same drive with the same
// medium. The kernel's exclusive open then refuses one that is still in use.
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <poll.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/vfs.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <fts.h>

#define UDISKS "org.freedesktop.UDisks2"
#define UDISKS_PATH "/org/freedesktop/UDisks2"

// Drives are sold in decimal units. Use them wherever an image meets a drive.
static NSString *diskSize(unsigned long long bytes)
{
    gchar *text = g_format_size(bytes);
    NSString *size = [NSString stringWithUTF8String:text];
    g_free(text);
    return size;
}

static GDBusConnection *diskBus(GError **error)
{
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SYSTEM,NULL,error);
    // GLib would otherwise end the app if the system bus restarted.
    if (bus) g_dbus_connection_set_exit_on_close(bus,FALSE);
    return bus;
}

// A password prompt can stay open for as long as the user needs, so only
// requests that never ask have a time limit.
static GVariant *diskCall(NSString *object, const char *interface, const char *method, GVariant *arguments,
    GUnixFDList *given, GUnixFDList **received, int timeout, GCancellable *cancel, GError **error)
{
    GDBusConnection *bus = diskBus(error);
    if (!bus) {
        if (arguments) g_variant_unref(g_variant_ref_sink(arguments));
        return NULL;
    }
    GVariant *reply = g_dbus_connection_call_with_unix_fd_list_sync(bus,UDISKS,[object UTF8String],interface,method,
        arguments,NULL,G_DBUS_CALL_FLAGS_NONE,timeout,given,received,cancel,error);
    g_object_unref(bus);
    return reply;
}

static GVariant *diskOptions(void) { return g_variant_new("(a{sv})",NULL); }

static GVariant *diskObjects(GError **error)
{
    GVariant *reply = diskCall(@UDISKS_PATH,"org.freedesktop.DBus.ObjectManager","GetManagedObjects",
        NULL,NULL,NULL,10000,NULL,error);
    if (!reply) return NULL;
    GVariant *objects = g_variant_get_child_value(reply,0);
    g_variant_unref(reply);
    return objects;
}

// A request turned down before it began, so the drive is as it was.
static BOOL diskRefused(GError *error)
{
    if (!error) return NO;
    gchar *remote = g_dbus_error_get_remote_error(error);
    BOOL refused = remote && (strstr(remote,"NotAuthorized") || g_str_has_suffix(remote,"DeviceBusy") ||
        g_str_has_suffix(remote,"ServiceUnknown"));
    g_free(remote);
    return refused;
}

// One sentence for a request UDisks turned down.
static NSString *diskFailure(GError *error, NSString *name)
{
    if (!error) return [NSString stringWithFormat:@"“%@” could not be opened.",name];
    if (g_error_matches(error,G_IO_ERROR,G_IO_ERROR_CANCELLED)) return @"Canceled";
    gchar *remote = g_dbus_error_get_remote_error(error);
    NSString *kind = remote ? [NSString stringWithUTF8String:remote] : @"";
    NSString *text = [NSString stringWithUTF8String:error->message];
    g_free(remote);
    NSLog(@"Files: UDisks refused %@: %@",name,text);
    if ([kind rangeOfString:@"NotAuthorized"].location != NSNotFound)
        return @"Permission was not given. Nothing was changed.";
    if ([kind hasSuffix:@"DeviceBusy"] || [text rangeOfString:@"busy" options:NSCaseInsensitiveSearch].location != NSNotFound)
        return [NSString stringWithFormat:@"“%@” is in use. Close its files and try again.",name];
    if ([kind hasSuffix:@"ServiceUnknown"] || g_error_matches(error,G_IO_ERROR,G_IO_ERROR_NOT_FOUND))
        return @"Drives can’t be reached right now. Restart the computer and try again.";
    return [NSString stringWithFormat:@"“%@” could not be opened.",name];
}

// Property lookups in one object's a{sa{sv}}.
static GVariant *diskInterface(GVariant *object, const char *name)
{
    return object ? g_variant_lookup_value(object,name,G_VARIANT_TYPE_VARDICT) : NULL;
}
static NSString *diskString(GVariant *properties, const char *key)
{
    const char *value = NULL;
    if (!properties || !g_variant_lookup(properties,key,"&s",&value)) return @"";
    return [NSString stringWithUTF8String:value] ?: @"";
}
static NSString *diskObjectPath(GVariant *properties, const char *key)
{
    const char *value = NULL;
    if (!properties || !g_variant_lookup(properties,key,"&o",&value)) return @"/";
    return [NSString stringWithUTF8String:value];
}
static BOOL diskFlag(GVariant *properties, const char *key)
{
    gboolean value = FALSE;
    return properties && g_variant_lookup(properties,key,"b",&value) && value;
}
static unsigned long long diskNumber(GVariant *properties, const char *key)
{
    guint64 value = 0;
    if (properties) g_variant_lookup(properties,key,"t",&value);
    return value;
}
static unsigned diskCount(GVariant *properties, const char *key)
{
    guint32 value = 0;
    if (properties) g_variant_lookup(properties,key,"u",&value);
    return value;
}
static NSString *diskBytes(GVariant *value)
{
    if (!value || !g_variant_is_of_type(value,G_VARIANT_TYPE_BYTESTRING)) return @"";
    const char *text = g_variant_get_bytestring(value);
    return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:text length:strlen(text)] ?: @"";
}
static NSString *diskPath(GVariant *properties, const char *key)
{
    GVariant *value = properties ? g_variant_lookup_value(properties,key,G_VARIANT_TYPE_BYTESTRING) : NULL;
    NSString *path = diskBytes(value);
    if (value) g_variant_unref(value);
    return path;
}
static NSArray *diskMountPoints(GVariant *object)
{
    NSMutableArray *paths = [NSMutableArray array];
    GVariant *filesystem = diskInterface(object,UDISKS ".Filesystem");
    GVariant *points = filesystem ? g_variant_lookup_value(filesystem,"MountPoints",G_VARIANT_TYPE("aay")) : NULL;
    for (gsize i = 0; points && i < g_variant_n_children(points); i++) {
        GVariant *point = g_variant_get_child_value(points,i);
        NSString *path = diskBytes(point);
        if ([path length]) [paths addObject:path];
        g_variant_unref(point);
    }
    if (points) g_variant_unref(points);
    if (filesystem) g_variant_unref(filesystem);
    return paths;
}

// What a drive can be formatted for. People choose where it will be used, and
// the file system and the kind of partition follow from that.
typedef struct {
    const char *type;               // as UDisks names the file system
    const char *mbr, *gpt;          // its partition in each kind of table
    const char *tool;               // what UDisks runs to make it
    NSString *use, *name, *note;
    unsigned limit;                 // the longest name, in UTF-16 units or in bytes
    BOOL bytes, plain;              // counted in UTF-8 bytes; capital letters and digits only
    unsigned long long largest;     // the largest drive it suits, or 0
} FilesFormat;

#define GPT_DATA "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7"
#define GPT_LINUX "0fc63daf-8483-4772-8e79-3d69d8477de4"
// Where the older kind of partition table ends. A larger drive gets the newer.
static const unsigned long long diskTableLimit = 2000000000000ULL;
enum { FilesFormatAnywhere, FilesFormatDevices, FilesFormatWindows, FilesFormatLinux, FilesFormatCount };
// A test points a tool somewhere else, so this is not const.
static FilesFormat diskFormats[FilesFormatCount] = {
    { "exfat", "0x07", GPT_DATA, "/usr/sbin/mkfs.exfat", @"Windows, Mac and Linux", @"exFAT",
        @"Best for most drives. Works with Windows, Mac and Linux computers, phones, and most TVs and consoles "
        "made since about 2010.", 15, NO, NO, 0 },
    { "vfat", "0x0c", GPT_DATA, "/usr/sbin/mkfs.vfat", @"Cameras, TVs and older devices", @"FAT32",
        @"Works with nearly everything, old or new. No single file can be larger than 4 GB.", 11, YES, YES, diskTableLimit },
    { "ntfs", "0x07", GPT_DATA, "/usr/sbin/mkfs.ntfs", @"Windows only", @"NTFS",
        @"For a drive that stays with Windows PCs. A Mac can open its files but can’t change them.", 32, NO, NO, 0 },
    { "ext4", "0x83", GPT_LINUX, "/usr/sbin/mkfs.ext4", @"Linux only", @"ext4",
        @"Keeps permissions and links the way Linux does. Windows and Mac can’t open it.", 16, YES, NO, 0 },
};

// The name as a volume of this format carries it, or nil and what to change.
static NSString *formatVolumeName(const FilesFormat *format, NSString *typed, NSString **problem)
{
    NSString *name = [typed ?: @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *wrong = nil;
    if (format->plain) {
        name = [name uppercaseString];
        NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -_"];
        if ([[name stringByTrimmingCharactersInSet:allowed] length]) wrong = @"Use only letters, numbers and spaces for these devices.";
    } else {
        NSMutableCharacterSet *refused = [NSMutableCharacterSet controlCharacterSet];
        [refused addCharactersInString:format->bytes ? @"/" : @"\"*/:<>?\\|"];
        if ([name rangeOfCharacterFromSet:refused].location != NSNotFound)
            wrong = format->bytes ? @"A name can’t include slashes." : @"A name can’t include \" * / : < > ? \\ or |.";
    }
    NSUInteger length = format->bytes ? [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : [name length];
    if (![name length]) wrong = @"Enter a name for the drive.";
    else if (!wrong && length > format->limit)
        wrong = format->bytes && [name length] <= format->limit ? @"Use a shorter name."
            : [NSString stringWithFormat:@"Use up to %u characters.",format->limit];
    if (wrong && problem) *problem = wrong;
    return wrong ? nil : name;
}

// A Windows installer, which a PC only starts from a FAT32 volume. FAT files
// stay under 4 GB, so a larger install.wim is split the way Windows Setup reads.
static unsigned long long fatFileLimit = 0xffffffffULL;
static unsigned splitPartSize = 3800;       // MiB, as Microsoft's own steps use
#define WIM_TOOL "/usr/bin/wimlib-imagex"

@interface FilesInstaller : NSObject {
@public
    unsigned long long bytes, needs;        // in files, and with room for a volume around them
    BOOL split;
    NSString *obstacle;                     // why a drive can't be made from it
}
@end
@implementation FilesInstaller
- (void)dealloc { [obstacle release]; [super dealloc]; }
@end

@interface FilesDrive : NSObject {
@public
    NSString *object, *device, *title, *media, *identity;
    unsigned long long size;
    BOOL optical, blank, rewritable, readOnly, dataDisc;
    NSArray *volumes;           // names of what is on it
    NSArray *mounts;            // where those are open now
    NSArray *mounted;           // the UDisks objects behind them
    NSArray *unlocked;          // encrypted volumes that have to be locked again
    NSArray *numbers;           // device numbers of the drive and its parts
}
- (NSString *)label;
- (BOOL)holds:(NSString *)path;
- (BOOL)holdsPath:(NSString *)path;
- (NSString *)refusalForImage:(NSString *)path installer:(FilesInstaller *)installer;
- (NSString *)refusalAsSource;
- (NSArray *)formats;
- (NSString *)refusalForFormat;
@end

// The first bytes of an image say how a computer would treat it.
typedef struct {
    BOOL disc;                      // an ISO 9660 or UDF file system
    BOOL startsFromDrive;           // carries a partition table as well
    unsigned long long discBytes;   // the length the file system claims
} FilesImageTraits;

static FilesImageTraits imageTraits(int fd)
{
    FilesImageTraits traits = { NO, NO, 0 };
    unsigned char sector[2048];
    if (pread(fd,sector,sizeof sector,0) == sizeof sector && sector[510] == 0x55 && sector[511] == 0xaa)
        for (int i = 446; i < 510; i += 16) if (sector[i + 4]) traits.startsFromDrive = YES;
    for (int i = 16; i < 24; i++) {
        if (pread(fd,sector,sizeof sector,i * 2048LL) != sizeof sector) break;
        if (i == 16 && sector[0] == 1 && !memcmp(sector + 1,"CD001",5)) {
            traits.disc = YES;
            traits.discBytes = (sector[80] | sector[81] << 8 | sector[82] << 16 | (unsigned long long)sector[83] << 24) *
                (sector[128] | sector[129] << 8);
        }
        if (!memcmp(sector + 1,"NSR0",4)) traits.disc = YES;
    }
    return traits;
}
static FilesImageTraits imageTraitsAtPath(NSString *path)
{
    FilesImageTraits traits = { NO, NO, 0 };
    int fd = open([path fileSystemRepresentation],O_RDONLY|O_CLOEXEC|O_NONBLOCK);
    if (fd < 0) return traits;
    traits = imageTraits(fd);
    close(fd);
    return traits;
}

static NSString *discWriter(void)
{
    NSString *path = getenv("LUMEN_DISC_WRITER") ? [NSString stringWithUTF8String:getenv("LUMEN_DISC_WRITER")] : @"/usr/bin/xorriso";
    return [[LMFSNode nodeWithPath:path] isExecutable] ? path : nil;
}

@implementation FilesDrive
- (void)dealloc
{
    [object release]; [device release]; [title release]; [media release]; [identity release];
    [volumes release]; [mounts release]; [mounted release]; [unlocked release]; [numbers release];
    [super dealloc];
}
// A maker's name, a size and what is on it: enough to tell two sticks apart.
- (NSString *)label
{
    NSMutableArray *parts = [NSMutableArray arrayWithObject:title];
    if (optical) [parts addObject:blank ? [@"Blank " stringByAppendingString:media] : media];
    if (size && !blank) [parts addObject:diskSize(size)];
    if ([volumes count]) [parts addObject:[volumes componentsJoinedByString:@", "]];
    return [parts componentsJoinedByString:@" · "];
}
- (BOOL)holds:(NSString *)path
{
    struct stat st;
    if (![path length] || stat([path fileSystemRepresentation],&st)) return NO;
    if ([numbers containsObject:[NSNumber numberWithUnsignedLongLong:st.st_dev]]) return YES;
    // Btrfs and overlays report a number of their own, so compare paths too.
    for (NSString *mount in mounts)
        if ([path isEqual:mount] || [path hasPrefix:[mount stringByAppendingString:@"/"]]) return YES;
    return NO;
}
// The same by the path alone, for the main thread: it never asks the drive.
- (BOOL)holdsPath:(NSString *)path
{
    for (NSString *mount in mounts)
        if ([path isEqual:mount] || [path hasPrefix:[mount stringByAppendingString:@"/"]]) return YES;
    return NO;
}
- (NSString *)refusalForImage:(NSString *)path installer:(FilesInstaller *)installer
{
    struct stat st;
    if (stat([path fileSystemRepresentation],&st) || !S_ISREG(st.st_mode) || !st.st_size) return @"The image is empty or unavailable.";
    if ([self holds:path]) return [NSString stringWithFormat:@"“%@” holds the image itself.",title];
    if (optical) {
        if (!discWriter()) return @"Install the xorriso package to write discs.";
        if (!blank && !rewritable) return [NSString stringWithFormat:@"The disc in “%@” isn’t blank and can’t be written again.",title];
        if (!imageTraitsAtPath(path).disc) return [NSString stringWithFormat:@"The disc in “%@” needs a disc image, and this one is for a drive.",title];
        return nil;
    }
    if (readOnly) return [NSString stringWithFormat:@"“%@” is write-protected.",title];
    if (installer) {
        if (installer->obstacle) return installer->obstacle;
        if (access("/usr/sbin/mkfs.vfat",X_OK)) return @"Install the dosfstools package to write a Windows installer to a drive.";
        if (installer->split && access(WIM_TOOL,X_OK)) return @"Install the wimtools package to write this Windows installer to a drive.";
    }
    unsigned long long needs = installer ? installer->needs : (unsigned long long)st.st_size;
    if (size < needs) return [NSString stringWithFormat:@"“%@” holds %@. The image needs %@.",title,diskSize(size),diskSize(needs)];
    return nil;
}
- (NSString *)refusalAsSource
{
    if (optical && blank) return [NSString stringWithFormat:@"The disc in “%@” is blank.",title];
    if (optical && !dataDisc) return [NSString stringWithFormat:@"The disc in “%@” has audio tracks, which a disk image can’t hold.",title];
    return nil;
}
// What this computer can format it for, as numbers into diskFormats.
- (NSArray *)formats
{
    NSMutableArray *found = [NSMutableArray array];
    for (int i = 0; i < FilesFormatCount; i++)
        if (!access(diskFormats[i].tool,X_OK) && (!diskFormats[i].largest || size <= diskFormats[i].largest))
            [found addObject:[NSNumber numberWithInt:i]];
    return found;
}
- (NSString *)refusalForFormat
{
    if (optical) return [NSString stringWithFormat:@"“%@” holds a disc. A disc is erased when an image is written to it.",title];
    if (readOnly) return [NSString stringWithFormat:@"“%@” is write-protected.",title];
    if (size < 16 << 20) return [NSString stringWithFormat:@"“%@” is too small to format.",title];
    if (![[self formats] count]) return [NSString stringWithFormat:@"“%@” can’t be formatted on this computer.",title];
    return nil;
}
@end

static NSString *discKind(NSString *media)
{
    NSDictionary *names = [NSDictionary dictionaryWithObjectsAndKeys:
        @"CD",@"optical_cd", @"CD-R",@"optical_cd_r", @"CD-RW",@"optical_cd_rw", @"DVD",@"optical_dvd",
        @"DVD-R",@"optical_dvd_r", @"DVD-RW",@"optical_dvd_rw", @"DVD-RAM",@"optical_dvd_ram",
        @"DVD+R",@"optical_dvd_plus_r", @"DVD+RW",@"optical_dvd_plus_rw", @"DVD+R DL",@"optical_dvd_plus_r_dl",
        @"DVD+RW DL",@"optical_dvd_plus_rw_dl", @"Blu-ray",@"optical_bd", @"BD-R",@"optical_bd_r", @"BD-RE",@"optical_bd_re",nil];
    return [names objectForKey:media] ?: @"disc";
}

static BOOL isAttachedMount(NSString *path)
{
    return [path hasPrefix:@"/media/"] || [path hasPrefix:@"/run/media/"];
}

// Whole drives a person can unplug or a disc they can take out. Internal
// drives never appear, and neither does a removable one this system runs from.
static NSArray *drivesFrom(GVariant *objects)
{
    NSMutableDictionary *blocks = [NSMutableDictionary dictionary], *all = [NSMutableDictionary dictionary];
    GVariantIter iter;
    const char *path;
    GVariant *item;
    g_variant_iter_init(&iter,objects);
    while (g_variant_iter_next(&iter,"{&o@a{sa{sv}}}",&path,&item)) {
        NSString *key = [NSString stringWithUTF8String:path];
        [all setObject:[NSValue valueWithPointer:item] forKey:key];
        GVariant *block = diskInterface(item,UDISKS ".Block");
        if (block) { [blocks setObject:[NSValue valueWithPointer:item] forKey:key]; g_variant_unref(block); }
    }
    NSMutableArray *drives = [NSMutableArray array];
    for (NSString *key in [[blocks allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        GVariant *object = [[blocks objectForKey:key] pointerValue];
        GVariant *block = diskInterface(object,UDISKS ".Block"), *part = diskInterface(object,UDISKS ".Partition");
        NSString *driveKey = diskObjectPath(block,"Drive");
        GVariant *info = diskInterface([[all objectForKey:driveKey] pointerValue],UDISKS ".Drive");
        NSString *bus = diskString(info,"ConnectionBus"), *medium = diskString(info,"Media");
        NSArray *accepts = nil;
        GVariant *compatible = info ? g_variant_lookup_value(info,"MediaCompatibility",G_VARIANT_TYPE_STRING_ARRAY) : NULL;
        if (compatible) {
            NSMutableArray *kinds = [NSMutableArray array];
            for (gsize i = 0; i < g_variant_n_children(compatible); i++) {
                GVariant *kind = g_variant_get_child_value(compatible,i);
                [kinds addObject:[NSString stringWithUTF8String:g_variant_get_string(kind,NULL)]];
                g_variant_unref(kind);
            }
            accepts = kinds;
            g_variant_unref(compatible);
        }
        BOOL optical = [medium hasPrefix:@"optical"] || [[accepts firstObject] hasPrefix:@"optical"];
        BOOL blank = diskFlag(info,"OpticalBlank");
        BOOL attached = optical || diskFlag(info,"Removable") || diskFlag(info,"MediaRemovable") ||
            [bus isEqual:@"usb"] || [bus isEqual:@"sdio"];
        BOOL wanted = info && !part && attached && diskFlag(info,"MediaAvailable") && !diskFlag(block,"HintSystem") &&
            !diskFlag(block,"HintIgnore") && (diskNumber(block,"Size") || blank);
        if (wanted) {
            NSMutableArray *names = [NSMutableArray array], *mounts = [NSMutableArray array], *mounted = [NSMutableArray array];
            NSMutableArray *unlocked = [NSMutableArray array], *numbers = [NSMutableArray array];
            NSMutableSet *family = [NSMutableSet setWithObject:key];
            // Parts of this drive, then whatever was unlocked from one of them.
            for (int pass = 0; pass < 2; pass++) for (NSString *other in blocks) {
                GVariant *candidate = [[blocks objectForKey:other] pointerValue];
                GVariant *their = diskInterface(candidate,UDISKS ".Block"), *table = diskInterface(candidate,UDISKS ".Partition");
                NSString *backing = diskObjectPath(their,"CryptoBackingDevice");
                if ([diskObjectPath(table,"Table") isEqual:key]) [family addObject:other];
                if (![backing isEqual:@"/"] && [family containsObject:backing]) {
                    [family addObject:other];
                    if (![unlocked containsObject:backing]) [unlocked addObject:backing];
                }
                g_variant_unref(their);
                if (table) g_variant_unref(table);
            }
            for (NSString *member in [[family allObjects] sortedArrayUsingSelector:@selector(compare:)]) {
                GVariant *each = [[blocks objectForKey:member] pointerValue];
                GVariant *theirs = diskInterface(each,UDISKS ".Block");
                [numbers addObject:[NSNumber numberWithUnsignedLongLong:diskNumber(theirs,"DeviceNumber")]];
                NSString *name = diskString(theirs,"IdLabel");
                if ([name length] && !diskFlag(theirs,"HintIgnore") && ![names containsObject:name]) [names addObject:name];
                NSArray *points = diskMountPoints(each);
                if ([points count]) { [mounts addObjectsFromArray:points]; [mounted addObject:member]; }
                g_variant_unref(theirs);
            }
            for (NSString *mount in mounts) if (!isAttachedMount(mount)) wanted = NO;
            if (wanted) {
                FilesDrive *drive = [[FilesDrive new] autorelease];
                NSString *vendor = [diskString(info,"Vendor") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                NSString *model = [diskString(info,"Model") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                NSString *full = ![vendor length] || [[model lowercaseString] hasPrefix:[vendor lowercaseString]] ? model
                    : [[vendor stringByAppendingFormat:@" %@",model] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                drive->title = [([full length] ? full : optical ? @"Disc drive" : [bus isEqual:@"usb"] ? @"USB drive" : @"Drive") copy];
                drive->object = [key copy];
                drive->device = [diskPath(block,"Device") copy];
                drive->size = blank ? 0 : diskNumber(block,"Size");
                drive->optical = optical;
                drive->blank = blank;
                drive->media = [discKind(medium) copy];
                drive->rewritable = [medium hasSuffix:@"_rw"] || [medium hasSuffix:@"_rw_dl"] || [medium hasSuffix:@"_ram"] || [medium hasSuffix:@"_re"];
                drive->readOnly = diskFlag(block,"ReadOnly");
                drive->dataDisc = diskCount(info,"OpticalNumDataTracks") && !diskCount(info,"OpticalNumAudioTracks");
                drive->volumes = [names copy]; drive->mounts = [mounts copy]; drive->mounted = [mounted copy];
                drive->unlocked = [unlocked copy]; drive->numbers = [numbers copy];
                // Replugging a stick or changing a disc moves the detection time.
                drive->identity = [[NSString alloc] initWithFormat:@"%@|%@|%@|%@|%llu|%llu|%llu|%d",driveKey,
                    diskString(info,"Id"),diskString(info,"Serial"),drive->device,diskNumber(block,"DeviceNumber"),
                    diskNumber(info,"TimeMediaDetected"),drive->size,blank];
                [drives addObject:drive];
            }
        }
        if (info) g_variant_unref(info);
        if (part) g_variant_unref(part);
        g_variant_unref(block);
    }
    for (NSValue *value in [all allValues]) g_variant_unref([value pointerValue]);
    return drives;
}

static NSArray *attachedDrives(NSString **failure)
{
    GError *error = NULL;
    GVariant *objects = diskObjects(&error);
    if (!objects) {
        if (failure) *failure = diskFailure(error,@"Drives");
        g_clear_error(&error);
        return nil;
    }
    NSArray *drives = drivesFrom(objects);
    g_variant_unref(objects);
    return drives;
}

// The same drive holding the same medium as when it was picked, or nil.
static FilesDrive *sameDrive(FilesDrive *picked)
{
    for (FilesDrive *drive in attachedDrives(NULL)) if ([drive->identity isEqual:picked->identity]) return drive;
    return nil;
}

// Close what is open on a drive. Nothing is forced: a file in use stops here.
static NSString *closeVolumes(FilesDrive *drive, GCancellable *cancel)
{
    GError *error = NULL;
    for (int step = 0; step < 2; step++) for (NSString *part in step ? drive->unlocked : drive->mounted) {
        GVariant *reply = diskCall(part,step ? UDISKS ".Encrypted" : UDISKS ".Filesystem",step ? "Lock" : "Unmount",
            diskOptions(),NULL,NULL,G_MAXINT,cancel,&error);
        if (!reply) {
            NSString *failure = diskFailure(error,drive->title);
            g_clear_error(&error);
            return failure;
        }
        g_variant_unref(reply);
    }
    return nil;
}
static void reopenVolumes(FilesDrive *drive)
{
    for (NSString *part in drive->mounted) {
        GVariant *reply = diskCall(part,UDISKS ".Filesystem","Mount",diskOptions(),NULL,NULL,30000,NULL,NULL);
        if (reply) g_variant_unref(reply);
    }
}

// The drive as root opens it, for an account that needs no password to be root,
// or -1. UDisks would ask for one: polkit does not read sudo's rules.
static int openDriveUnasked(FilesDrive *drive, BOOL writing, int flags)
{
    // Beside this program.
    NSString *opener = [[[[NSFileManager defaultManager] pathContentOfSymbolicLinkAtPath:@"/proc/self/exe"]
        stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"open-drive"];
    const char *root = getenv("LUMEN_AS_ROOT") ?: "/usr/lib/lumenstep/as-root";     // a test's stand-in
    int pair[2], fd = -1;
    if (access(root,X_OK) || !opener || access([opener fileSystemRepresentation],X_OK) ||
        socketpair(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0,pair)) return -1;
    GSubprocessLauncher *launcher = g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_STDERR_SILENCE);
    g_subprocess_launcher_take_stdout_fd(launcher,pair[1]);
    GSubprocess *task = g_subprocess_launcher_spawn(launcher,NULL,root,"--unasked",[opener fileSystemRepresentation],
        [drive->device fileSystemRepresentation],[[[drive->numbers firstObject] description] UTF8String],
        writing ? "rw" : "r",[[NSString stringWithFormat:@"%d",flags] UTF8String],NULL);
    g_object_unref(launcher);
    if (task && g_subprocess_wait_check(task,NULL,NULL)) {
        char byte, control[CMSG_SPACE(sizeof fd)];
        struct iovec part = {&byte,1};
        struct msghdr message = {.msg_iov = &part, .msg_iovlen = 1, .msg_control = control, .msg_controllen = sizeof control};
        struct cmsghdr *head = recvmsg(pair[0],&message,MSG_CMSG_CLOEXEC) == 1 ? CMSG_FIRSTHDR(&message) : NULL;
        if (head && head->cmsg_type == SCM_RIGHTS) memcpy(&fd,CMSG_DATA(head),sizeof fd);
    }
    if (task) g_object_unref(task);
    close(pair[0]);
    return fd;
}

static int openDrive(FilesDrive *drive, BOOL writing, GCancellable *cancel, NSString **failure)
{
    int flags = (drive->optical ? 0 : O_EXCL)|O_CLOEXEC, ready = openDriveUnasked(drive,writing,flags);
    if (ready >= 0) return ready;
    GError *error = NULL;
    GUnixFDList *list = NULL;
    GVariantBuilder options;
    g_variant_builder_init(&options,G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&options,"{sv}","flags",g_variant_new_int32(flags));
    GVariant *reply = diskCall(drive->object,UDISKS ".Block","OpenDevice",
        g_variant_new("(sa{sv})",writing ? "rw" : "r",&options),NULL,&list,G_MAXINT,cancel,&error);
    int fd = -1;
    if (reply && list) {
        gint32 handle = -1;
        g_variant_get(reply,"(h)",&handle);
        fd = g_unix_fd_list_get(list,handle,&error);
    }
    if (reply) g_variant_unref(reply);
    if (list) g_object_unref(list);
    struct stat st;
    // The path can name another device by the time a password was typed.
    if (fd >= 0 && (fstat(fd,&st) || (S_ISBLK(st.st_mode) &&
        ![[drive->numbers firstObject] isEqual:[NSNumber numberWithUnsignedLongLong:st.st_rdev]]))) {
        close(fd);
        fd = -1;
    }
    if (fd < 0) *failure = diskFailure(error,drive->title);
    g_clear_error(&error);
    return fd;
}

// Open one volume and return its folder.
static NSString *openVolume(NSString *object, NSString *name, NSString **failure)
{
    NSString *place = nil;
    GError *error = NULL;
    GVariant *reply = diskCall(object,UDISKS ".Filesystem","Mount",diskOptions(),NULL,NULL,G_MAXINT,NULL,&error);
    if (reply) {
        const char *where = NULL;
        g_variant_get(reply,"(&s)",&where);
        place = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:where length:strlen(where)];
        g_variant_unref(reply);
        return place;
    }
    // The desktop's automounter may have been first.
    GVariant *objects = diskObjects(NULL);
    GVariant *item = objects ? g_variant_lookup_value(objects,[object UTF8String],NULL) : NULL;
    place = [diskMountPoints(item) firstObject];
    if (item) g_variant_unref(item);
    if (objects) g_variant_unref(objects);
    if (!place) *failure = diskFailure(error,name);
    g_clear_error(&error);
    return place;
}
// Close the volume open at a folder. A thumbnailer can hold it for a moment.
static BOOL closeVolumeAt(NSString *folder)
{
    for (int tries = 0; tries < 10; tries++) {
        if (tries) g_usleep(300000);
        NSString *object = nil;
        GVariant *objects = diskObjects(NULL), *item;
        if (!objects) return NO;
        GVariantIter iter;
        const char *key;
        g_variant_iter_init(&iter,objects);
        while (g_variant_iter_next(&iter,"{&o@a{sa{sv}}}",&key,&item)) {
            if ([diskMountPoints(item) containsObject:folder]) object = [NSString stringWithUTF8String:key];
            g_variant_unref(item);
        }
        g_variant_unref(objects);
        if (!object) return YES;
        GVariant *reply = diskCall(object,UDISKS ".Filesystem","Unmount",diskOptions(),NULL,NULL,30000,NULL,NULL);
        if (reply) { g_variant_unref(reply); return YES; }
    }
    return NO;
}

// Open an image as a read-only drive and return the folder to show. The
// system lets go of the image by itself once its last volume is closed.
// opened says whether this call opened it, so a borrower knows to close it.
static NSString *openDiskImage(NSString *path, BOOL *opened, NSString **failure)
{
    NSString *name = [path lastPathComponent];
    GError *error = NULL;
    GVariant *objects = diskObjects(&error), *reply = NULL;
    NSString *loop = nil;
    BOOL ours = NO;
    if (objects) {
        GVariantIter iter;
        const char *key;
        GVariant *item;
        g_variant_iter_init(&iter,objects);
        while (g_variant_iter_next(&iter,"{&o@a{sa{sv}}}",&key,&item)) {
            GVariant *info = diskInterface(item,UDISKS ".Loop"), *block = diskInterface(item,UDISKS ".Block");
            if (info && diskFlag(block,"ReadOnly") && [diskPath(info,"BackingFile") isEqual:path])
                loop = [NSString stringWithUTF8String:key];
            if (info) g_variant_unref(info);
            if (block) g_variant_unref(block);
            g_variant_unref(item);
        }
        g_variant_unref(objects);
    }
    if (!error && !loop) {
        int fd = open([path fileSystemRepresentation],O_RDONLY|O_CLOEXEC|O_NONBLOCK);
        struct stat st;
        if (fd < 0 || fstat(fd,&st) || !S_ISREG(st.st_mode)) {
            if (fd >= 0) close(fd);
            *failure = [NSString stringWithFormat:@"“%@” can’t be read.",name];
            return nil;
        }
        GUnixFDList *list = g_unix_fd_list_new();
        int handle = g_unix_fd_list_append(list,fd,NULL);
        close(fd);
        GVariantBuilder options;
        g_variant_builder_init(&options,G_VARIANT_TYPE_VARDICT);
        g_variant_builder_add(&options,"{sv}","read-only",g_variant_new_boolean(TRUE));
        reply = diskCall(@UDISKS_PATH "/Manager",UDISKS ".Manager","LoopSetup",g_variant_new("(ha{sv})",handle,&options),
            list,NULL,G_MAXINT,NULL,&error);
        g_object_unref(list);
        if (reply) {
            const char *made = NULL;
            g_variant_get(reply,"(&o)",&made);
            loop = [NSString stringWithUTF8String:made];
            ours = YES;
            g_variant_unref(reply);
        }
    }
    if (!loop) {
        *failure = diskFailure(error,name);
        g_clear_error(&error);
        return nil;
    }
    // Partitions of the image can take a moment to appear.
    NSMutableDictionary *found = [NSMutableDictionary dictionary], *hidden = [NSMutableDictionary dictionary];
    NSUInteger seen = 0;
    for (int tries = 0; tries < 20 && (!seen || [found count] != seen); tries++) {
        seen = [found count];
        if (tries) g_usleep(100000);
        objects = diskObjects(NULL);
        if (!objects) break;
        [hidden removeAllObjects];
        GVariantIter iter;
        const char *key;
        GVariant *item;
        g_variant_iter_init(&iter,objects);
        while (g_variant_iter_next(&iter,"{&o@a{sa{sv}}}",&key,&item)) {
            NSString *object = [NSString stringWithUTF8String:key];
            GVariant *files = diskInterface(item,UDISKS ".Filesystem"), *block = diskInterface(item,UDISKS ".Block");
            GVariant *part = diskInterface(item,UDISKS ".Partition");
            if (files && block && ([object isEqual:loop] || [diskObjectPath(part,"Table") isEqual:loop]))
                [diskFlag(block,"HintIgnore") ? hidden : found setObject:
                    [NSNumber numberWithUnsignedLongLong:diskNumber(block,"Size")] forKey:object];
            if (files) g_variant_unref(files);
            if (block) g_variant_unref(block);
            if (part) g_variant_unref(part);
            g_variant_unref(item);
        }
        g_variant_unref(objects);
    }
    if (![found count]) [found setDictionary:hidden];
    NSString *folder = nil;
    unsigned long long largest = 0;
    for (NSString *object in [[found allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *place = openVolume(object,name,failure);
        unsigned long long size = [[found objectForKey:object] unsignedLongLongValue];
        if (place && (!folder || size > largest)) { folder = place; largest = size; }
    }
    if (folder) reply = diskCall(loop,UDISKS ".Loop","SetAutoclear",g_variant_new("(ba{sv})",TRUE,NULL),NULL,NULL,10000,NULL,NULL);
    else reply = ours ? diskCall(loop,UDISKS ".Loop","Delete",diskOptions(),NULL,NULL,10000,NULL,NULL) : NULL;
    if (reply) g_variant_unref(reply);
    if (opened) *opened = ours && folder;
    if (folder) *failure = nil;
    else if (![found count]) *failure = [NSString stringWithFormat:@"“%@” has no files that can be shown.",name];
    return folder;
}

// The regular files and folders below a folder, each folder before its files.
static NSArray *installerFiles(NSString *folder)
{
    NSMutableArray *found = [NSMutableArray array];
    char *roots[] = { (char *)[folder fileSystemRepresentation], NULL };
    size_t skip = strlen(roots[0]) + 1;
    FTS *walk = fts_open(roots,FTS_PHYSICAL|FTS_NOCHDIR,NULL);
    if (!walk) return nil;
    BOOL failed = NO;
    for (FTSENT *entry; (entry = fts_read(walk));) {
        if (entry->fts_info == FTS_DNR || entry->fts_info == FTS_ERR || entry->fts_info == FTS_NS) failed = YES;
        if (!entry->fts_level || (entry->fts_info != FTS_D && entry->fts_info != FTS_F)) continue;
        NSString *path = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:entry->fts_path + skip
            length:strlen(entry->fts_path + skip)];
        [found addObject:[NSArray arrayWithObjects:path,[NSNumber numberWithBool:entry->fts_info == FTS_D],
            [NSNumber numberWithUnsignedLongLong:entry->fts_info == FTS_D ? 0 : entry->fts_statp->st_size],nil]];
    }
    fts_close(walk);
    return failed ? nil : found;
}
static BOOL isInstallWim(NSString *path) { return [[path lowercaseString] isEqual:@"sources/install.wim"]; }

// What a folder holds if it is a Windows installer that PCs start by UEFI.
static FilesInstaller *windowsInstaller(NSString *folder)
{
    NSArray *files = installerFiles(folder);
    NSMutableSet *names = [NSMutableSet set];
    FilesInstaller *installer = [[FilesInstaller new] autorelease];
    BOOL starts = NO;
    for (NSArray *file in files) {
        NSString *path = [file objectAtIndex:0], *name = [path lowercaseString];
        unsigned long long size = [[file objectAtIndex:2] unsignedLongLongValue];
        [names addObject:name];
        if ([name hasPrefix:@"efi/boot/boot"] && [name hasSuffix:@".efi"]) starts = YES;
        installer->bytes += size;
        installer->needs += (size + 0xffff) & ~0xffffULL;       // the largest FAT32 cluster
        if (size <= fatFileLimit) continue;
        if (isInstallWim(path)) installer->split = YES;
        else if (!installer->obstacle) installer->obstacle = [[NSString alloc] initWithFormat:
            @"This Windows installer has a file of %@, “%@”, that a drive PCs can start from can’t hold.",diskSize(size),[path lastPathComponent]];
    }
    if (!starts || ![names containsObject:@"sources/boot.wim"] || !([names containsObject:@"sources/install.wim"] ||
        [names containsObject:@"sources/install.esd"] || [names containsObject:@"sources/install.swm"])) return nil;
    installer->needs += installer->needs / 100 + (64 << 20);    // tables, and a little air
    return installer;
}
// Open an image just long enough to see whether it is one. An image that
// starts from a drive as it is needs no look.
static FilesInstaller *installerInImage(NSString *path)
{
    FilesImageTraits traits = imageTraitsAtPath(path);
    if (!traits.disc || traits.startsFromDrive) return nil;
    NSString *failure = nil;
    BOOL opened = NO;
    NSString *folder = openDiskImage(path,&opened,&failure);
    if (!folder) return nil;
    FilesInstaller *installer = windowsInstaller(folder);
    if (opened) closeVolumeAt(folder);
    return installer;
}

// Erase a drive and give it one volume. erased says whether that began: a
// request that was refused leaves the drive as it was, and any other failure
// may not have.
static NSString *formatDrive(FilesDrive *drive, const FilesFormat *format, NSString *label, BOOL *erased,
    GCancellable *cancel, NSString **failure)
{
    GError *error = NULL;
    // FAT stops where the older table does, so a larger drive keeps that table
    // and one volume of that size.
    BOOL large = drive->size > diskTableLimit, fat = !strcmp(format->type,"vfat");
    BOOL newer = large && !fat;
    GVariant *reply = diskCall(drive->object,UDISKS ".Block","Format",g_variant_new("(sa{sv})",newer ? "gpt" : "dos",NULL),
        NULL,NULL,G_MAXINT,cancel,&error);
    if (reply) {
        g_variant_unref(reply);
        GVariantBuilder options;
        g_variant_builder_init(&options,G_VARIANT_TYPE_VARDICT);
        g_variant_builder_add(&options,"{sv}","label",g_variant_new_string([label UTF8String]));
        // A Linux volume belongs to root unless it is handed over.
        if (!strcmp(format->type,"ext4")) g_variant_builder_add(&options,"{sv}","take-ownership",g_variant_new_boolean(TRUE));
        // mkfs.vfat makes FAT16 of a small volume, which has a number of its own.
        const char *kind = newer ? format->gpt : fat && drive->size >> 9 <= 1064960 + 2048 ? "0x0e" : format->mbr;
        // Zero takes the whole drive.
        reply = diskCall(drive->object,UDISKS ".PartitionTable","CreatePartitionAndFormat",
            g_variant_new("(ttssa{sv}sa{sv})",(guint64)1 << 20,(guint64)(large && fat ? diskTableLimit : 0),kind,"",NULL,
                format->type,&options),NULL,NULL,G_MAXINT,cancel,&error);
        *erased = YES;
    } else *erased = !diskRefused(error);
    NSString *object = nil;
    if (reply) {
        const char *made = NULL;
        g_variant_get(reply,"(&o)",&made);
        object = [NSString stringWithUTF8String:made];
        g_variant_unref(reply);
    } else *failure = diskFailure(error,drive->title);
    g_clear_error(&error);
    return object;
}
static unsigned long long volumeNumber(NSString *object)
{
    GVariant *objects = diskObjects(NULL);
    GVariant *item = objects ? g_variant_lookup_value(objects,[object UTF8String],NULL) : NULL;
    GVariant *block = diskInterface(item,UDISKS ".Block");
    unsigned long long number = diskNumber(block,"DeviceNumber");
    if (block) g_variant_unref(block);
    if (item) g_variant_unref(item);
    if (objects) g_variant_unref(objects);
    return number;
}
