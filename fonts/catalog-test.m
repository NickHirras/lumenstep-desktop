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
    NSString *second;
    assert([again installFontFileAtPath:source installedFamily:NULL installedPath:&second error:&error]);
    assert(!error && ![path isEqual:second] && [fm contentsEqualAtPath:path andPath:second]);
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
    puts("Catalog, coverage, favorites, file identity, Keep Both, Trash and failed cache passed");
}
