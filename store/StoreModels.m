// SPDX-License-Identifier: GPL-2.0-or-later
#import "StoreModels.h"
#include <ctype.h>
#include <string.h>

#define SET_COPY(ivar, val) do { NSString *_c = [(val) copy]; [(ivar) release]; (ivar) = _c; } while (0)
#define SET_RETAIN(ivar, val) do { id _r = [(val) retain]; [(ivar) release]; (ivar) = _r; } while (0)

@implementation StorePackage
- (void)dealloc {
    [name release]; [displayName release]; [summary release]; [fullDescription release];
    [version release]; [installedVersion release]; [section release]; [architecture release];
    [maintainer release]; [homepage release]; [depends release]; [localDebPath release];
    [debContents release];
    [super dealloc];
}
- (NSString *)name { return name ?: @""; }
- (void)setName:(NSString *)v { SET_COPY(name, v); }
- (NSString *)displayName { return displayName ?: [self name]; }
- (void)setDisplayName:(NSString *)v { SET_COPY(displayName, v); }
- (NSString *)summary { return summary ?: @""; }
- (void)setSummary:(NSString *)v { SET_COPY(summary, v); }
- (NSString *)fullDescription { return fullDescription ?: [self summary]; }
- (void)setFullDescription:(NSString *)v { SET_COPY(fullDescription, v); }
- (NSString *)version { return version ?: @""; }
- (void)setVersion:(NSString *)v { SET_COPY(version, v); }
- (NSString *)installedVersion { return installedVersion ?: @""; }
- (void)setInstalledVersion:(NSString *)v { SET_COPY(installedVersion, v); }
- (NSString *)section { return section ?: @"misc"; }
- (void)setSection:(NSString *)v { SET_COPY(section, v); }
- (NSString *)architecture { return architecture ?: @"amd64"; }
- (void)setArchitecture:(NSString *)v { SET_COPY(architecture, v); }
- (NSString *)maintainer { return maintainer ?: @""; }
- (void)setMaintainer:(NSString *)v { SET_COPY(maintainer, v); }
- (NSString *)homepage { return homepage ?: @""; }
- (void)setHomepage:(NSString *)v { SET_COPY(homepage, v); }
- (NSString *)depends { return depends ?: @""; }
- (void)setDepends:(NSString *)v { SET_COPY(depends, v); }
- (NSString *)localDebPath { return localDebPath; }
- (void)setLocalDebPath:(NSString *)v { SET_COPY(localDebPath, v); }
- (NSString *)debContents { return debContents ?: @""; }
- (void)setDebContents:(NSString *)v { SET_COPY(debContents, v); }
- (long long)installedSizeKB { return installedSizeKB; }
- (void)setInstalledSizeKB:(long long)v { installedSizeKB = v; }
- (long long)downloadSizeBytes { return downloadSizeBytes; }
- (void)setDownloadSizeBytes:(long long)v { downloadSizeBytes = v; }
- (BOOL)isInstalled { return installed; }
- (void)setInstalled:(BOOL)v { installed = v; }
- (BOOL)isUpgradable { return upgradable; }
- (void)setUpgradable:(BOOL)v { upgradable = v; }
- (BOOL)isFeatured { return featured; }
- (void)setFeatured:(BOOL)v { featured = v; }
- (BOOL)detailsLoaded { return detailsLoaded; }
- (void)setDetailsLoaded:(BOOL)v { detailsLoaded = v; }
- (StoreCategory)category { return category; }
- (void)setCategory:(StoreCategory)v { category = v; }

- (NSString *)formattedInstalledSize {
    if (installedSizeKB <= 0) return @"--";
    if (installedSizeKB >= 1024 * 1024) {
        return [NSString stringWithFormat:@"%.1f GB", (double)installedSizeKB / (1024.0 * 1024.0)];
    }
    if (installedSizeKB >= 1024) {
        return [NSString stringWithFormat:@"%.1f MB", (double)installedSizeKB / 1024.0];
    }
    return [NSString stringWithFormat:@"%lld KB", installedSizeKB];
}

- (NSString *)categoryTitle {
    return [StoreValidators titleForCategory:category];
}

- (NSString *)monogram {
    NSString *d = [self displayName];
    if (![d length]) return @"PK";
    NSArray *parts = [d componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@" .-_/"]];
    NSMutableString *out = [NSMutableString string];
    for (NSString *p in parts) {
        if ([p length] && [out length] < 2) {
            [out appendString:[[p substringToIndex:1] uppercaseString]];
        }
    }
    if ([out length] < 2 && [d length] >= 2) {
        return [[d substringToIndex:2] uppercaseString];
    }
    return [out length] ? (NSString *)out : @"PK";
}

- (int)accentBgHex {
    static const int bgs[] = {
        0xdfeaff, 0xede5ff, 0xd8f1eb, 0xfbe7d8, 0xf7e1ee, 0xe1edfa, 0xe8f3d8
    };
    return bgs[([[self name] hash]) % 7];
}

- (int)accentFgHex {
    static const int fgs[] = {
        0x1d5cd1, 0x6744ba, 0x1b7a68, 0xb2541c, 0x9f3b74, 0x2665a5, 0x457c1c
    };
    return fgs[([[self name] hash]) % 7];
}
@end

@implementation StoreRepository
- (void)dealloc {
    [repoId release]; [filePath release]; [format release]; [uris release];
    [suites release]; [components release]; [signedBy release];
    [super dealloc];
}
- (NSString *)repoId { return repoId ?: @""; }
- (void)setRepoId:(NSString *)v { SET_COPY(repoId, v); }
- (NSString *)filePath { return filePath ?: @""; }
- (void)setFilePath:(NSString *)v { SET_COPY(filePath, v); }
- (NSString *)format { return format ?: @"APT"; }
- (void)setFormat:(NSString *)v { SET_COPY(format, v); }
- (NSString *)uris { return uris ?: @""; }
- (void)setUris:(NSString *)v { SET_COPY(uris, v); }
- (NSString *)suites { return suites ?: @""; }
- (void)setSuites:(NSString *)v { SET_COPY(suites, v); }
- (NSString *)components { return components ?: @""; }
- (void)setComponents:(NSString *)v { SET_COPY(components, v); }
- (NSString *)signedBy { return signedBy ?: @""; }
- (void)setSignedBy:(NSString *)v { SET_COPY(signedBy, v); }
- (BOOL)isEnabled { return enabled; }
- (void)setEnabled:(BOOL)v { enabled = v; }
- (BOOL)isManagedByStore { return managedByStore; }
- (void)setManagedByStore:(BOOL)v { managedByStore = v; }
@end

@implementation StoreScreenshot
- (void)dealloc {
    [version release]; [smallURL release]; [fullURL release];
    [smallImage release]; [fullImage release];
    [super dealloc];
}
- (NSString *)version { return version ?: @""; }
- (void)setVersion:(NSString *)v { SET_COPY(version, v); }
- (NSString *)smallURL { return smallURL ?: @""; }
- (void)setSmallURL:(NSString *)v { SET_COPY(smallURL, v); }
- (NSString *)fullURL { return fullURL ?: @""; }
- (void)setFullURL:(NSString *)v { SET_COPY(fullURL, v); }
- (NSImage *)smallImage { return smallImage; }
- (void)setSmallImage:(NSImage *)v { SET_RETAIN(smallImage, v); }
- (NSImage *)fullImage { return fullImage; }
- (void)setFullImage:(NSImage *)v { SET_RETAIN(fullImage, v); }
@end

@implementation StoreTransactionPreview
- (void)dealloc {
    [action release]; [title release]; [targetName release]; [targetPath release];
    [toInstall release]; [toUpgrade release]; [toRemove release];
    [downloadSummary release]; [diskSummary release]; [rawOutput release];
    [repoId release]; [repoURI release]; [repoSuite release]; [repoComponents release];
    [repoKeyringPath release]; [keySummary release]; [errorMessage release];
    [super dealloc];
}
- (NSString *)action { return action ?: @""; }
- (void)setAction:(NSString *)v { SET_COPY(action, v); }
- (NSString *)title { return title ?: @""; }
- (void)setTitle:(NSString *)v { SET_COPY(title, v); }
- (NSString *)targetName { return targetName ?: @""; }
- (void)setTargetName:(NSString *)v { SET_COPY(targetName, v); }
- (NSString *)targetPath { return targetPath ?: @""; }
- (void)setTargetPath:(NSString *)v { SET_COPY(targetPath, v); }
- (NSArray *)toInstall { return toInstall ?: [NSArray array]; }
- (void)setToInstall:(NSArray *)v { SET_RETAIN(toInstall, v); }
- (NSArray *)toUpgrade { return toUpgrade ?: [NSArray array]; }
- (void)setToUpgrade:(NSArray *)v { SET_RETAIN(toUpgrade, v); }
- (NSArray *)toRemove { return toRemove ?: [NSArray array]; }
- (void)setToRemove:(NSArray *)v { SET_RETAIN(toRemove, v); }
- (NSString *)downloadSummary { return downloadSummary ?: @""; }
- (void)setDownloadSummary:(NSString *)v { SET_COPY(downloadSummary, v); }
- (NSString *)diskSummary { return diskSummary ?: @""; }
- (void)setDiskSummary:(NSString *)v { SET_COPY(diskSummary, v); }
- (NSString *)rawOutput { return rawOutput ?: @""; }
- (void)setRawOutput:(NSString *)v { SET_COPY(rawOutput, v); }
- (NSString *)repoId { return repoId ?: @""; }
- (void)setRepoId:(NSString *)v { SET_COPY(repoId, v); }
- (NSString *)repoURI { return repoURI ?: @""; }
- (void)setRepoURI:(NSString *)v { SET_COPY(repoURI, v); }
- (NSString *)repoSuite { return repoSuite ?: @""; }
- (void)setRepoSuite:(NSString *)v { SET_COPY(repoSuite, v); }
- (NSString *)repoComponents { return repoComponents ?: @""; }
- (void)setRepoComponents:(NSString *)v { SET_COPY(repoComponents, v); }
- (NSString *)repoKeyringPath { return repoKeyringPath ?: @""; }
- (void)setRepoKeyringPath:(NSString *)v { SET_COPY(repoKeyringPath, v); }
- (NSString *)keySummary { return keySummary ?: @""; }
- (void)setKeySummary:(NSString *)v { SET_COPY(keySummary, v); }
- (BOOL)isOk { return ok; }
- (void)setOk:(BOOL)v { ok = v; }
- (NSString *)errorMessage { return errorMessage ?: @""; }
- (void)setErrorMessage:(NSString *)v { SET_COPY(errorMessage, v); }
@end

@implementation StoreValidators

+ (BOOL)isValidPackageName:(NSString *)name {
    if (![name isKindOfClass:[NSString class]]) return NO;
    const char *s = [name UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 2 || len > 128) return NO;
    if (!(islower((unsigned char)s[0]) || isdigit((unsigned char)s[0]))) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(islower(c) || isdigit(c) || c == '+' || c == '.' || c == '-')) return NO;
    }
    return YES;
}

+ (BOOL)isValidRepoId:(NSString *)repoId {
    if (![repoId isKindOfClass:[NSString class]]) return NO;
    const char *s = [repoId UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 2 || len > 48) return NO;
    if (!(islower((unsigned char)s[0]) || isdigit((unsigned char)s[0]))) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(islower(c) || isdigit(c) || c == '-')) return NO;
    }
    return YES;
}

+ (BOOL)isValidRepoURI:(NSString *)uri allowFile:(BOOL)allowFile {
    if (![uri isKindOfClass:[NSString class]]) return NO;
    const char *s = [uri UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 10 || len > 512) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c <= 0x20 || c >= 0x7f || c == '"' || c == '\'' || c == '\\' ||
            c == '#' || c == '[' || c == ']' || c == '<' || c == '>' || c == '`') {
            return NO;
        }
    }
    if (strncmp(s, "https://", 8) == 0) {
        const char *host = s + 8;
        if (!isalnum((unsigned char)host[0])) return NO;
        const char *slash = strchr(host, '/');
        size_t hlen = slash ? (size_t)(slash - host) : strlen(host);
        if (hlen < 1 || hlen > 253) return NO;
        if (strchr(host, '@') && (!slash || strchr(host, '@') < slash)) return NO;
        return YES;
    }
    if (allowFile && strncmp(s, "file:///", 8) == 0) {
        if (strstr(s + 7, "/../") != NULL || strcmp(s + len - 3, "/..") == 0) return NO;
        return YES;
    }
    return NO;
}

+ (BOOL)isValidSuite:(NSString *)suite {
    if (![suite isKindOfClass:[NSString class]]) return NO;
    const char *s = [suite UTF8String];
    if (!s) return NO;
    size_t len = strlen(s);
    if (len < 1 || len > 64) return NO;
    if (!isalnum((unsigned char)s[0]) || s[len - 1] == '/') return NO;
    if (strstr(s, "..") != NULL) return NO;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (!(isalnum(c) || c == '.' || c == '_' || c == '-' || c == '/')) return NO;
    }
    return YES;
}

+ (BOOL)isValidComponents:(NSString *)components normalizedCSV:(NSString **)outCSV {
    if (![components isKindOfClass:[NSString class]]) return NO;
    NSArray *parts = [components componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@", \t"]];
    NSMutableArray *clean = [NSMutableArray array];
    for (NSString *raw in parts) {
        if (![raw length]) continue;
        const char *s = [raw UTF8String];
        if (!s) return NO;
        size_t len = strlen(s);
        if (len < 1 || len > 32 || !isalnum((unsigned char)s[0])) return NO;
        for (size_t i = 0; i < len; i++) {
            unsigned char c = (unsigned char)s[i];
            if (!(isalnum(c) || c == '.' || c == '_' || c == '-')) return NO;
        }
        [clean addObject:raw];
        if ([clean count] > 8) return NO;
    }
    if (![clean count]) return NO;
    if (outCSV) *outCSV = [clean componentsJoinedByString:@","];
    return YES;
}

+ (BOOL)isValidScreenshotURL:(NSString *)urlString {
    if (![urlString isKindOfClass:[NSString class]]) return NO;
    if (![urlString hasPrefix:@"https://screenshots.debian.net/"]) return NO;
    if ([urlString length] > 512) return NO;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n\"'<>\\"];
    if ([urlString rangeOfCharacterFromSet:bad].location != NSNotFound) return NO;
    return YES;
}

+ (StoreCategory)categoryForSection:(NSString *)section packageName:(NSString *)name {
    NSString *sec = [[section ?: @"" lowercaseString] lastPathComponent];
    if ([sec isEqual:@"graphics"] || [sec isEqual:@"sound"] || [sec isEqual:@"video"])
        return StoreCategoryCreate;
    if ([sec isEqual:@"editors"] || [sec isEqual:@"text"] || [sec isEqual:@"tex"] ||
        [sec isEqual:@"mail"] || [sec isEqual:@"doc"])
        return StoreCategoryProductivity;
    if ([sec isEqual:@"devel"] || [sec isEqual:@"vcs"] || [sec isEqual:@"interpreters"] ||
        [sec isEqual:@"python"] || [sec isEqual:@"rust"] || [sec isEqual:@"golang"] ||
        [sec isEqual:@"gnustep"] || [sec isEqual:@"perl"] || [sec isEqual:@"ruby"] ||
        [sec isEqual:@"java"] || [sec isEqual:@"ocaml"] || [sec isEqual:@"lisp"] ||
        [sec isEqual:@"debug"])
        return StoreCategoryDeveloper;
    if ([sec isEqual:@"net"] || [sec isEqual:@"web"] || [sec isEqual:@"comm"] ||
        [sec isEqual:@"news"] || [sec isEqual:@"httpd"])
        return StoreCategoryInternet;
    if ([sec isEqual:@"games"])
        return StoreCategoryGames;
    if ([sec isEqual:@"science"] || [sec isEqual:@"math"] || [sec isEqual:@"education"] ||
        [sec isEqual:@"electronics"] || [sec isEqual:@"hamradio"])
        return StoreCategoryScience;
    return StoreCategorySystem;
}

+ (NSString *)titleForCategory:(StoreCategory)cat {
    switch (cat) {
        case StoreCategoryDiscover: return @"Discover";
        case StoreCategoryCreate: return @"Create & Design";
        case StoreCategoryProductivity: return @"Productivity";
        case StoreCategoryDeveloper: return @"Developer Tools";
        case StoreCategoryInternet: return @"Internet & Media";
        case StoreCategoryGames: return @"Games";
        case StoreCategoryScience: return @"Science & Math";
        case StoreCategorySystem: return @"System & Utilities";
        case StoreCategoryInstalled: return @"Installed";
        case StoreCategoryUpdates: return @"Updates";
        case StoreCategoryRepositories: return @"Repositories";
        case StoreCategoryLocalDeb: return @"Local .deb";
    }
    return @"Discover";
}

+ (NSString *)humanDisplayNameForPackage:(NSString *)name {
    static NSDictionary *pretty = nil;
    if (!pretty) {
        pretty = [[NSDictionary alloc] initWithObjectsAndKeys:
            @"GIMP", @"gimp",
            @"Inkscape", @"inkscape",
            @"Blender", @"blender",
            @"Krita", @"krita",
            @"Darktable", @"darktable",
            @"Audacity", @"audacity",
            @"VLC Media Player", @"vlc",
            @"MPV Player", @"mpv",
            @"LibreOffice", @"libreoffice",
            @"FeatherPad", @"featherpad",
            @"Mousepad", @"mousepad",
            @"GWorkspace", @"gworkspace.app",
            @"SimpleAgenda", @"agenda.app",
            @"AddressManager", @"addressmanager.app",
            @"GNUMail", @"gnumail.app",
            @"TextEdit", @"textedit.app",
            @"EdenMath", @"edenmath.app",
            @"KeePassXC", @"keepassxc",
            @"Firefox ESR", @"firefox-esr",
            @"Thunderbird", @"thunderbird",
            @"Neovim", @"neovim",
            @"Git", @"git",
            @"htop", @"htop",
            @"Stellarium", @"stellarium",
            @"SuperTuxKart", @"supertuxkart",
            @"0 A.D.", @"0ad",
            @"Minetest", @"minetest",
            @"Geany", @"geany",
            @"Rhythmbox", @"rhythmbox",
            @"Ghostwriter", @"ghostwriter",
            @"OBS Studio", @"obs-studio",
            @"Shotcut", @"shotcut",
            @"GParted", @"gparted",
            @"Wireshark", @"wireshark",
            @"FileZilla", @"filezilla",
            @"GNU Octave", @"octave",
            nil];
    }
    NSString *mapped = [pretty objectForKey:name];
    if (mapped) return mapped;
    NSString *clean = name ?: @"";
    if ([clean hasSuffix:@".app"]) {
        clean = [clean substringToIndex:[clean length] - 4];
    }
    return clean;
}

+ (NSArray *)featuredPackageNames {
    static NSArray *list = nil;
    if (!list) {
        list = [[NSArray alloc] initWithObjects:
            @"gimp",
            @"inkscape",
            @"blender",
            @"vlc",
            @"audacity",
            @"krita",
            @"libreoffice",
            @"keepassxc",
            @"stellarium",
            @"neovim",
            @"gworkspace.app",
            @"agenda.app",
            @"gnumail.app",
            @"textedit.app",
            @"featherpad",
            @"supertuxkart",
            @"darktable",
            @"mpv",
            nil];
    }
    return list;
}

@end
