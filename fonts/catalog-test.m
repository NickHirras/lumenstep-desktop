// SPDX-License-Identifier: GPL-2.0-or-later
#import "FontCatalog.h"
#include <assert.h>
#include <unistd.h>

@interface FailedCache : LFFontCatalog
@end
@implementation FailedCache
- (BOOL)refreshCache:(NSString *)directory { return NO; }
@end

static LFTypefaceFace *findFace(LFFontCatalog *catalog,NSString *path) {
    for (LFTypefaceFamily *family in [catalog allFamilies])
        for (LFTypefaceFace *face in [family faces])
            if ([[face filePath] isEqual:path]) return face;
    return nil;
}
int main(void) {
    NSAutoreleasePool *pool = [NSAutoreleasePool new];
    assert(getenv("LUMEN_DISPOSABLE_TEST") && [NSHomeDirectory() isEqual:@"/home/lumen"]);
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *source = @"/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf";
    LFFontCatalog *catalog = [FailedCache new];
    assert([catalog reloadCatalog]);
    LFTypefaceFace *system = findFace(catalog,source);
    assert(system && [system covers:'A'] && ![system covers:0xffff] && [system glyphCount] > 1000);
    [system ensureMetadataLoaded];
    assert([[system languages] count] && [[system copyrightNotice] length]);
    assert(![catalog removeUserFontFace:system error:NULL]);
    assert([catalog toggleFavoriteFamily:@"Offline family"]);
    assert([catalog toggleFavoriteFamily:[system family]]);
    // A damaged list is kept beside a new one, and favorites work again.
    NSString *list = [LFFontCatalog defaultFavoritesFilePath], *aside = [[list stringByDeletingPathExtension]
        stringByAppendingString:@"-damaged.plist"];
    NSData *good = [NSData dataWithContentsOfFile:list], *bad = [NSData dataWithBytes:"(\"DejaVu Sa" length:11];
    for (int i=0; i<2; i++) {
        assert([bad writeToFile:list atomically:YES]);
        LFFontCatalog *damaged = [LFFontCatalog new];
        assert(![damaged isFavoriteFamily:@"Inter"] && [damaged toggleFavoriteFamily:@"Inter"]);
        assert([[NSArray arrayWithContentsOfFile:list] isEqual:[NSArray arrayWithObject:@"Inter"]]);
        assert(![damaged toggleFavoriteFamily:@"Inter"]);
        assert([[NSData dataWithContentsOfFile:aside] isEqual:bad]);
        [damaged release];
        aside = [[list stringByDeletingPathExtension] stringByAppendingString:@"-damaged-1.plist"];
    }
    // Two windows change one list, and entries that are not names do not block it.
    assert([good writeToFile:list atomically:YES]);
    LFFontCatalog *other = [LFFontCatalog new];
    assert([other toggleFavoriteFamily:@"From another window"]);
    assert([catalog toggleFavoriteFamily:@"Inter"] && [catalog isFavoriteFamily:@"From another window"]);
    assert([[NSArray arrayWithContentsOfFile:list] count] == 4);
    assert([[[NSArray arrayWithContentsOfFile:list] arrayByAddingObject:[NSArray array]] writeToFile:list atomically:YES]);
    assert(![catalog toggleFavoriteFamily:@"Inter"] && ![catalog toggleFavoriteFamily:@"From another window"]);
    [other release];
    LFFontCatalog *again = [LFFontCatalog new];
    assert([again isFavoriteFamily:@"Offline family"] && [again isFavoriteFamily:[system family]]);
    assert([again reloadCatalog] && [again countForCollection:LFCollectionFavorites] == 1);
    assert([[again familiesInCollection:LFCollectionMonospace matchingQuery:@"DejaVuSansMono-Bold"] count]);
    NSString *dir = [catalog userFontsDirectory], *family, *path, *error;
    assert(!symlink("/tmp",[dir fileSystemRepresentation]));
    assert(![catalog installFontFileAtPath:source installedFamily:NULL installedPath:NULL error:&error]);
    assert(!unlink([dir fileSystemRepresentation]));
    assert(![catalog installFontFileAtPath:@"/tmp/broken.ttf" installedFamily:NULL installedPath:NULL error:&error]);
    assert([catalog installFontFileAtPath:source installedFamily:&family installedPath:&path error:&error]);
    assert(error && [family isEqual:[system family]] && [fm contentsEqualAtPath:source andPath:path]);
    assert(![catalog alreadyInstalled]);
    // The same font again, also under another name, is the one that is here.
    NSString *second, *renamed = @"/tmp/Downloaded (1).ttf", *different = @"/tmp/different/DejaVuSansMono-Bold.ttf";
    assert([fm copyItemAtPath:source toPath:renamed error:NULL]);
    for (NSString *file in [NSArray arrayWithObjects:source,renamed,nil]) {
        assert([again installFontFileAtPath:file installedFamily:&family installedPath:&second error:&error]);
        assert(!error && [again alreadyInstalled] && [path isEqual:second] && [family isEqual:[system family]]);
        assert([[fm contentsOfDirectoryAtPath:dir error:NULL] count] == 1);
    }
    // Another font under the same name is kept as well.
    NSMutableData *changed = [NSMutableData dataWithContentsOfFile:source];
    [changed increaseLengthBy:4];
    assert([fm createDirectoryAtPath:@"/tmp/different" withIntermediateDirectories:YES attributes:nil error:NULL]);
    assert([changed writeToFile:different atomically:YES]);
    assert([again installFontFileAtPath:different installedFamily:NULL installedPath:&second error:&error]);
    assert(!error && ![again alreadyInstalled] && ![path isEqual:second]);
    assert([fm contentsEqualAtPath:source andPath:path] && [fm contentsEqualAtPath:different andPath:second]);
    assert([catalog reloadCatalog]);
    LFTypefaceFace *stale = findFace(catalog,path);
    assert([catalog canRemoveFace:stale]);
    assert(!unlink([path fileSystemRepresentation]));
    assert(!symlink([second fileSystemRepresentation],[path fileSystemRepresentation]));
    assert(![catalog removeUserFontFace:stale error:&error] && [fm fileExistsAtPath:second]);
    assert(!unlink([path fileSystemRepresentation]));
    assert([fm copyItemAtPath:source toPath:path error:NULL]);
    assert(![catalog removeUserFontFace:stale error:&error]);
    assert([catalog removeUserFontFace:findFace(catalog,second) error:&error] && error);
    assert(![fm fileExistsAtPath:second] && [fm contentsEqualAtPath:source andPath:path]);
    assert([again reloadCatalog] && [again removeUserFontFace:findFace(again,path) error:&error] && !error);
    assert([fm fileExistsAtPath:source]);
    [again release]; [catalog release]; [pool drain];
    puts("Catalog, coverage, favorites, a damaged list, file identity, installing twice, Keep Both, Trash and failed cache passed");
}
