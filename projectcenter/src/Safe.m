// SPDX-License-Identifier: GPL-2.0-or-later
// Opening and saving that never costs a person the version that was there.
#import "Core.h"
#include <errno.h>
#include <sys/stat.h>
#include <unistd.h>

// The project file ---------------------------------------------------------

// NSFileWrapper removes the package that is there, writes the new one and reports success
// whatever happened, so a full disk leaves an empty project. Each file is written whole
// beside the one it replaces first. Files of other people in the package stay.
static IMP writeOriginal;
static BOOL writeWrapper(NSFileWrapper *self, SEL cmd, NSString *path, BOOL atomically, BOOL update) {
    if (![self isDirectory]) return ((BOOL(*)(id,SEL,id,BOOL,BOOL))writeOriginal)(self,cmd,path,atomically,update);
    NSDictionary *inside=[self fileWrappers];
    for (NSString *name in inside) if (![[inside objectForKey:name] isRegularFile])
        return ((BOOL(*)(id,SEL,id,BOOL,BOOL))writeOriginal)(self,cmd,path,atomically,update);
    BOOL made=!mkdir([path fileSystemRepresentation],0777), ok=made || errno==EEXIST;
    for (NSString *name in inside) {
        if (!ok) break;
        NSString *staged=[path stringByAppendingPathComponent:[@".lumen-" stringByAppendingString:name]];
        // Its size is read back: closing the file is where a full disk can show.
        NSData *data=[[inside objectForKey:name] regularFileContents];
        struct stat st;
        ok=[data writeToFile:staged atomically:NO] && !stat([staged fileSystemRepresentation],&st) && st.st_size==(off_t)[data length];
    }
    for (NSString *name in inside) {
        const char *staged=[[path stringByAppendingPathComponent:[@".lumen-" stringByAppendingString:name]] fileSystemRepresentation];
        if (ok) ok=!rename(staged,[[path stringByAppendingPathComponent:name] fileSystemRepresentation]);
        if (!ok) unlink(staged);
    }
    if (!ok && made) rmdir([path fileSystemRepresentation]);
    return ok;
}

// Upstream keeps the path of the project file without retaining it, so closing a project
// after saving it wrote to wherever that memory led by then, or crashed.
static IMP saveWindowsOriginal;
static BOOL saveWindows(PCProject *self, SEL cmd) {
    if (LPCGet(self,"wrapperPath"))
        LPCSet(self,"wrapperPath",[[self projectPath] stringByAppendingPathComponent:
            [[self projectName] stringByAppendingPathExtension:@"pcproj"]]);
    return ((BOOL(*)(id,SEL))saveWindowsOriginal)(self,cmd);
}

// Source files -------------------------------------------------------------

// Upstream shows a file it cannot read as an empty one, and Save then empties it. Older
// text is shown as it is and cannot be changed here.
NSString *LPCOlderText(NSString *path) {
    NSData *data=[NSData dataWithContentsOfFile:path];
    if (![data length] || [NSString stringWithContentsOfFile:path]) return nil;
    NSStringEncoding older[]={NSWindowsCP1252StringEncoding,NSISOLatin1StringEncoding};
    for (int i=0; i<2; i++) {
        NSString *text=[[[NSString alloc] initWithData:data encoding:older[i]] autorelease];
        if (text) return text;
    }
    return @"";
}
@implementation NSString (LPCOlderText)
- (void)LPCExplainOlderText {
    NSRunAlertPanel([NSString stringWithFormat:@"“%@” can only be read here",[self lastPathComponent]],
        @"It is not UTF-8 text, and saving it from here could damage it. To change it, open it in Editor, choose UTF-8 at the bottom of the window and save it.",@"OK",nil,nil);
}
@end

@interface NSObject (LPCSafeEditor)
- (BOOL)isEdited;
- (BOOL)revertFileToSaved;
@end
static NSDate *dateOf(NSString *path) {
    return [[[NSFileManager defaultManager] fileAttributesAtPath:path traverseLink:NO] fileModificationDate];
}
static BOOL explainNotSaved(NSString *path) {
    NSRunAlertPanel([NSString stringWithFormat:@"“%@” was not saved",[path lastPathComponent]],
        @"Check that there is space left and that the folder can be changed. Your changes are still here.",@"OK",nil,nil);
    return NO;
}
static IMP saveOriginal;
// Upstream offered to overwrite the other version or to lose this one.
static BOOL saveFile(id self, SEL cmd) {
    NSFileManager *files=[NSFileManager defaultManager];
    NSString *path=LPCGet(self,"_path"), *beside=nil;
    NSDate *now=dateOf(path), *known=LPCGet(self,"_lastSaveDate");
    BOOL gone=[self isEdited] && !now;
    if (gone) {
        if (NSRunAlertPanel([NSString stringWithFormat:@"“%@” was moved or deleted",[path lastPathComponent]],
                @"Save puts it back with your changes.",@"Save",@"Cancel",nil)!=NSAlertDefaultReturn) return NO;
        // Upstream asks its own question unless a file with the date it knows is there.
        if (![files createFileAtPath:path contents:[NSData data] attributes:nil]) return explainNotSaved(path);
        now=dateOf(path);
    } else if ([self isEdited] && ![now isEqual:known]) {
        for (int i=2; i<1000 && !beside; i++) {
            NSString *name=[[[path stringByDeletingPathExtension] stringByAppendingFormat:@" (%d)",i]
                stringByAppendingPathExtension:[path pathExtension]];
            if (![files fileExistsAtPath:name]) beside=name;
        }
        NSInteger answer=NSRunAlertPanel([NSString stringWithFormat:@"Another app also changed “%@”",[path lastPathComponent]],
            @"Save puts your version in the file, and keeps the other one beside it as “%@”.",
            @"Save",@"Cancel",LPCOlderText(path) ? nil : @"Use the Other Version",[beside lastPathComponent]);
        if (answer==NSAlertOtherReturn) [self revertFileToSaved];
        if (answer!=NSAlertDefaultReturn) return NO;
        if (!beside || ![files copyItemAtPath:path toPath:beside error:NULL]) {
            if (beside) [files removeItemAtPath:beside error:NULL];
            return explainNotSaved(path);
        }
    }
    if ([self isEdited] && ![now isEqual:known]) {
        LPCSet(self,"_lastSaveDate",[now retain]);
        [known release];
    }
    BOOL saved=((BOOL(*)(id,SEL))saveOriginal)(self,cmd);
    if (gone && !saved) unlink([path fileSystemRepresentation]);
    return saved;
}

void LPCInstallSafeEditor(void) { saveOriginal=LPCHook(NSClassFromString(@"PCEditor"),@selector(saveFile),(IMP)saveFile); }
void LPCInstallSafeProject(void) {
    saveWindowsOriginal=LPCHook([PCProject class],@selector(saveProjectWindowsAndPanels),(IMP)saveWindows);
    writeOriginal=LPCHook([NSFileWrapper class],@selector(writeToFile:atomically:updateFilenames:),(IMP)writeWrapper);
}
