// SPDX-License-Identifier: GPL-2.0-or-later
#import "LNProject.h"
#import "LNLibrary.h"
#import "../kit/LumenDisk.inc"
#include <assert.h>
#include <sys/stat.h>

@interface ProjectOwner : NSObject {
@public
    LNProject *completed;
}
@end
@implementation ProjectOwner
- (void)projectChecked:(LNProject *)project {
    assert([NSThread isMainThread]);
    completed=project;
}
@end

static void check(LNProject *project) {
    ProjectOwner *target=[[ProjectOwner new] autorelease];
    [project check:target];
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];
    while (!target->completed && [deadline timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(target->completed==project && ![project checking]);
}

static NSDictionary *probe(NSString *file) {
    LMDiskAsk *ask=[[LMDisk shared] askAgain:@"probe" path:file context:nil work:LNProjectProbe];
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:3];
    while (![ask isFinished] && [deadline timeIntervalSinceNow]>0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert([ask isFinished]);
    return [ask answer];
}

static void writeText(NSString *file, NSString *text) {
    assert([text writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
}

int main(void) {
    NSAutoreleasePool *pool=[NSAutoreleasePool new];
    char pattern[]="/tmp/notes-project-XXXXXX";
    NSString *root=[NSString stringWithUTF8String:mkdtemp(pattern)];
    NSString *folder=[root stringByAppendingPathComponent:@"PRIVATE"];
    NSString *sub=[folder stringByAppendingPathComponent:@"src"];
    NSString *file=[sub stringByAppendingPathComponent:@"code.m"];
    NSString *alias=[folder stringByAppendingPathComponent:@"alias"];
    NSString *fifo=[folder stringByAppendingPathComponent:@"pipe"];
    assert(mkdir([folder fileSystemRepresentation],0700)==0 && mkdir([sub fileSystemRepresentation],0700)==0);
    writeText(file,@"original");
    assert(!symlink([sub fileSystemRepresentation],[alias fileSystemRepresentation]));
    assert(!mkfifo([fifo fileSystemRepresentation],0600));
    assert(!probe(alias) && !probe([alias stringByAppendingPathComponent:@"code.m"]) && !probe(fifo));
    assert(!probe(@"/") && !probe(@"relative") && !probe(@"/proc/self/status"));
    NSDictionary *tree=probe(folder), *version=probe(file);
    assert(tree && version && ![tree isEqual:version]);
    writeText([folder stringByAppendingPathComponent:@".hidden"],@"unrelated");
    assert([tree isEqual:probe(folder)]);
    NSDictionary *task=[NSDictionary dictionaryWithObjectsAndKeys:@"open",@"id",@"check",@"type",@"Choose a route",@"text",nil];
    NSDictionary *done=[NSDictionary dictionaryWithObjectsAndKeys:@"done",@"id",@"check",@"type",
        @"Already decided",@"text",[NSNumber numberWithBool:YES],@"checked",nil];
    NSDictionary *other=LNBlank(@"Plans",[NSArray array]);
    NSDictionary *card=[NSDictionary dictionaryWithObjectsAndKeys:@"link",@"id",@"reference",@"type",
        [other objectForKey:@"id"],@"target",[NSArray arrayWithObject:@"excerpt"],@"ids",nil];
    NSMutableDictionary *note=[[LNBlank(@"Review",[NSArray array]) mutableCopy] autorelease];
    NSDictionary *hidden=[NSDictionary dictionaryWithObjectsAndKeys:@"secret",@"id",@"check",@"type",
        @"[[Private decision]]",@"text",@"draft",@"layer",nil];
    [note setObject:[NSArray arrayWithObjects:task,done,card,hidden,nil] forKey:@"objects"];
    [note setObject:[NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:
        @"draft",@"id",[NSNumber numberWithBool:YES],@"hidden",nil]] forKey:@"layers"];
    [note setObject:[NSNumber numberWithBool:YES] forKey:@"shared"];
    NSArray *ids=[NSArray arrayWithObject:@"open"];
    NSArray *sources=LNProjectLink(nil,file,ids,version);
    assert([sources count]==1 && !LNProjectLink(sources,file,ids,version));
    sources=LNProjectLink(sources,folder,[NSArray array],tree);
    [note setObject:sources forKey:@"project"];
    NSArray *library=[NSArray arrayWithObjects:note,other,nil];
    LNProject *project=[[[LNProject alloc] initWithNote:note] autorelease];
    assert([project matches:note] && ![project matches:other]);
    check(project);
    assert([[project status] isEqual:@"Sources unchanged"] && ![project reviewed]);
    assert([[project affectedIDs:note] count]==0);
    NSString *report=[project report:library];
    assert(![report containsString:@"Private decision"]);
    assert([LNProjectReviewIDs(note,nil) count]==3);
    assert([LNProjectReviewIDs(note,[NSArray arrayWithObject:@"secret"]) count]==0);
    assert([LNProjectReviewIDs(note,ids) isEqual:ids]);
    assert([report containsString:@"Choose a route"] && ![report containsString:@"Already decided"]);
    assert([report containsString:@"Live excerpt"] && [report containsString:@"Plans"]);
    assert([LNProjectDecisions(note) count]==1);
    assert([LNProjectDecisions([NSDictionary dictionaryWithObject:[NSArray arrayWithObject:done] forKey:@"objects"]) count]==0);

    // Both types of source notice an in-place edit. Neither a fresh check
    // nor asking for review advances the version saved in the library.
    writeText(file,@"changed");
    check(project);
    assert([[project status] isEqual:@"Sources changed"] && [[project affectedIDs:note] isEqual:ids]);
    NSArray *reviewed=[project reviewed];
    assert(![reviewed isEqual:sources] && [sources isEqual:[note objectForKey:@"project"]]);
    assert([[[project report:library] componentsSeparatedByString:@"Changed"] count]==3);
    check(project);
    assert([[project reviewed] isEqual:reviewed]);
    NSString *key=[note objectForKey:@"id"];
    NSArray *accepted=LNChange(library,key,@"project",reviewed);
    LNProject *fresh=[[[LNProject alloc] initWithNote:LNFind(accepted,key)] autorelease];
    check(fresh);
    assert([[fresh status] isEqual:@"Sources unchanged"] && ![project matches:LNFind(accepted,key)]);
    NSString *replacement=[root stringByAppendingPathComponent:@"new"];
    writeText(replacement,@"new contents");
    assert(!rename([replacement fileSystemRepresentation],[file fileSystemRepresentation]));
    check(fresh);
    assert([[fresh report:accepted] containsString:@"Replaced"]);
    assert(!unlink([file fileSystemRepresentation]));
    check(fresh);
    assert([[fresh status] isEqual:@"Source missing"]);
    assert([[[fresh reviewed] firstObject] isEqual:[reviewed firstObject]]);
    assert(!symlink([fifo fileSystemRepresentation],[file fileSystemRepresentation]));
    check(fresh);
    assert([[fresh status] isEqual:@"Source unavailable"]);
    assert(![[fresh affectedIDs:other] count]);

    NSDictionary *request=[NSDictionary dictionaryWithObjectsAndKeys:@"read",@"action",key,@"id",
        [NSNumber numberWithBool:YES],@"agent",nil];
    NSDictionary *read=LNRead(library,request);
    assert([read objectForKey:@"note"] && ![[read description] containsString:@"PRIVATE"]);
    assert(![[[LNKeep(library,key,ids) firstObject] allKeys] containsObject:@"project"]);
    assert(![LNProjectPrompt() containsString:@"PRIVATE"] && [LNProjectPrompt() containsString:@"attach"]);
    [[LMDisk shared] waitAtMost:0];
    ProjectOwner *target=[[ProjectOwner new] autorelease];
    [fresh check:target];
    [fresh cancel];
    [[LMDisk shared] waitAsUsual];
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
    assert(!target->completed);
    assert([[NSFileManager defaultManager] removeItemAtPath:root error:NULL]);
    puts("Notes project sources, review, open decisions and privacy passed.");
    [pool drain];
    return 0;
}
