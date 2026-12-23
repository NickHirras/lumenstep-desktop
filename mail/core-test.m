// SPDX-License-Identifier: GPL-2.0-or-later
// Headless checks for LMailCore. Uses only synthetic text and a temporary directory.
#import "LMailCore.h"
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures;
#define CHECK(...) do { if (!(__VA_ARGS__)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #__VA_ARGS__); failures++; } } while (0)

int main(void) {
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *problem = nil, *to = nil, *subject = nil, *body = nil;

    CHECK([LMailRecipient(@"maya@example.invalid", &problem) isEqual:@"maya@example.invalid"]);
    CHECK([LMailRecipient(@"  Maya Brooks <maya@example.invalid> ", &problem) isEqual:@"maya@example.invalid"]);
    CHECK([LMailRecipient(@"<maya+tag@sub.example.invalid>", &problem) isEqual:@"maya+tag@sub.example.invalid"]);
    CHECK(!LMailRecipient(@"", &problem) && [problem length]);
    CHECK(!LMailRecipient(@"a@example.invalid, b@example.invalid", &problem));
    CHECK(!LMailRecipient(@"a@example.invalid b@example.invalid", &problem));
    CHECK(!LMailRecipient(@"nobody", &problem));
    CHECK(!LMailRecipient(@"a@b", &problem));
    CHECK(!LMailRecipient(@"a@example.1", &problem));
    CHECK(!LMailRecipient(@"Name <a@example.invalid", &problem));
    CHECK(!LMailRecipient(@"a@.invalid", &problem));
    CHECK(!LMailRecipient(@"a b@example.invalid>", &problem));

    CHECK(!LMailPrepareSend(@"a@example.invalid", @"Hi\nthere", @"Line\r\nTwo\x01", &to, &subject, &body));
    CHECK([subject isEqual:@"Hi there"] && [body isEqual:@"Line\nTwo"] && [to isEqual:@"a@example.invalid"]);
    CHECK(LMailPrepareSend(@"a@example.invalid", @"Subject", @"  \n ", &to, &subject, &body));
    NSMutableString *big = [NSMutableString string];
    for (int i = 0; i < 3300; i++) [big appendString:@"0123456789"];
    CHECK(LMailPrepareSend(@"a@example.invalid", @"S", big, &to, &subject, &body));
    CHECK(LMailPrepareSend(@"a@example.invalid", [big substringToIndex:600], @"x", &to, &subject, &body));

    CHECK([LMailDisplayName(@"Maya Brooks <maya@example.invalid>") isEqual:@"Maya Brooks"]);
    CHECK([LMailDisplayName(@"\"Brooks, Maya\" <maya@example.invalid>") isEqual:@"Brooks, Maya"]);
    CHECK([LMailDisplayName(@"<maya@example.invalid>") isEqual:@"maya@example.invalid"]);
    CHECK([LMailSize(1200) isEqual:@"1 KB"] && [LMailSize(42) isEqual:@"42 B"] && [LMailSize(3500000) isEqual:@"3.5 MB"]);
    CHECK([LMailReplySubject(@"Plans") isEqual:@"Re: Plans"] && [LMailReplySubject(@"re: Plans") isEqual:@"re: Plans"]);
    CHECK([LMailForwardSubject(@"") isEqual:@"Fwd: "]);
    NSString *quote = LMailQuote(@"Hello\n\nBye", @"Maya <m@example.invalid>", @"Oct 15");
    CHECK([quote hasPrefix:@"\n\nOn Oct 15, Maya wrote:\n> Hello\n>\n> Bye"]);
    CHECK([LMailQuote(@"x", @"Maya", @"Yesterday") hasPrefix:@"\n\nMaya wrote:\n> x"]);
    CHECK([LMailCollapse(@"  a\n\n b\t c  ") isEqual:@"a b c"]);

    CHECK([LMailSafeFilename(@"../../etc/passwd") isEqual:@"passwd"]);
    CHECK([LMailSafeFilename(@"..\\x\\.bashrc") isEqual:@"bashrc"]);
    CHECK([LMailSafeFilename(@".hidden") isEqual:@"hidden"]);
    CHECK([LMailSafeFilename(@"a:b*c?.txt") isEqual:@"a_b_c_.txt"]);
    CHECK([LMailSafeFilename(@"") isEqual:@"attachment"] && [LMailSafeFilename(@"..") isEqual:@"attachment"]);

    NSData *decoded = LMailDecodeBase64(@"SGVsbG8s\nIFdvcmxkIQ==");
    CHECK([[[[NSString alloc] initWithData:decoded encoding:NSUTF8StringEncoding] autorelease] isEqual:@"Hello, World!"]);
    CHECK(LMailDecodeBase64(@"not*base64") == nil);
    CHECK([LMailDecodeBase64(@"") length] == 0);

    CHECK(LMailStatusFailed(@"Rejected by host") && LMailStatusFailed(@"conflict") && LMailStatusFailed(@"Offline"));
    CHECK(!LMailStatusFailed(@"Review on host") && !LMailStatusFailed(@"Applied to Google"));
    CHECK(!LMailStatusFailed(@"Message sent to errors@example.invalid"));

    CHECK(LMParsedMailtoURL(nil) == nil);
    CHECK(LMParsedMailtoURL(@"") == nil);
    CHECK(LMParsedMailtoURL(@"mailto") == nil);
    CHECK(LMParsedMailtoURL(@"https://example.invalid") == nil);
    NSDictionary *mEmpty = LMParsedMailtoURL(@"mailto:");
    CHECK(mEmpty && [[mEmpty objectForKey:@"to"] isEqual:@""] && [[mEmpty objectForKey:@"body"] isEqual:@""]);
    NSDictionary *mMulti = LMParsedMailtoURL(
        @"MAILTO:alice@example.invalid,bob@example.invalid?to=carol@example.invalid&cc=d@example.invalid&cc=e@example.invalid&bcc=f@example.invalid");
    CHECK([[mMulti objectForKey:@"to"] isEqual:@"alice@example.invalid, bob@example.invalid, carol@example.invalid"]);
    CHECK([[mMulti objectForKey:@"cc"] isEqual:@"d@example.invalid, e@example.invalid"]);
    CHECK([[mMulti objectForKey:@"bcc"] isEqual:@"f@example.invalid"]);
    NSDictionary *mPlus = LMParsedMailtoURL(
        @"mailto:user+tag@example.invalid?subject=C++%20%26%20Caf%C3%A9&body=Hello%20Caf%C3%A9%0D%0ALine%202%0DLine%203");
    CHECK([[mPlus objectForKey:@"to"] isEqual:@"user+tag@example.invalid"]);
    CHECK([[mPlus objectForKey:@"subject"] isEqual:@"C++ & Café"]);
    CHECK([[mPlus objectForKey:@"body"] isEqual:@"Hello Café\nLine 2\nLine 3"]);
    NSDictionary *mInject = LMParsedMailtoURL(
        @"mailto:alice@example.invalid%0D%0ABcc:evil@example.invalid?cc=c@example.invalid%0A&bcc=b@example.invalid%00&subject=Hi%0D%0AX-Evil:%20yes%00&attach=/etc/passwd&attachment=/etc/shadow&from=spoof@example.invalid");
    CHECK([[mInject objectForKey:@"to"] rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location == NSNotFound);
    CHECK([[mInject objectForKey:@"cc"] isEqual:@"c@example.invalid"]);
    CHECK([[mInject objectForKey:@"bcc"] isEqual:@"b@example.invalid"]);
    CHECK([[mInject objectForKey:@"subject"] isEqual:@"HiX-Evil: yes"]);
    CHECK([mInject objectForKey:@"attach"] == nil && [mInject objectForKey:@"attachment"] == nil && [mInject objectForKey:@"from"] == nil);
    CHECK([mInject count] == 5);

    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lumen-mail-core-%d", (int)getpid()]];
    NSString *downloads = [dir stringByAppendingPathComponent:@"dl"];
    [[NSFileManager defaultManager] createDirectoryAtPath:downloads withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *sample = [@"x" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *first = LMailSaveAttachment(downloads, @"../plan.txt", sample);
    CHECK([first hasSuffix:@"/plan.txt"]);
    CHECK([LMailSaveAttachment(downloads, @"plan.txt", [NSData data]) hasSuffix:@"plan (2).txt"]);
    CHECK([[NSData dataWithContentsOfFile:first] isEqual:sample]);
    NSString *alias = [downloads stringByAppendingPathComponent:@"alias"];
    CHECK(symlink("missing", [alias fileSystemRepresentation]) == 0);
    CHECK([LMailSaveAttachment(downloads, @"alias", sample) hasSuffix:@"alias (2)"]);
    CHECK(![[NSFileManager defaultManager] fileExistsAtPath:[downloads stringByAppendingPathComponent:@"missing"]]);

    NSDictionary *file = LMailImportFile(first, 1);
    CHECK([[file objectForKey:@"data"] isEqual:@"eA=="]);
    CHECK(![LMailImportFile(first, 0) objectForKey:@"data"]);
    CHECK(![LMailImportFile(alias, 1024) objectForKey:@"data"]);
    CHECK(![LMailImportFile(downloads, 1024) objectForKey:@"data"]);
    LMailDraftStore *store = [[LMailDraftStore alloc] initWithDirectory:[dir stringByAppendingPathComponent:@"drafts"]];
    CHECK([[store allDrafts] count] == 0);
    NSString *identifier = [LMailDraftStore newIdentifier];
    NSDictionary *draft = [NSDictionary dictionaryWithObjectsAndKeys:identifier, @"id", @"s1", @"source",
        @"a@example.invalid", @"to", @"Unsent", @"subject", @"Body text", @"body", nil];
    CHECK([store saveDraft:draft]);
    CHECK([store saveDraft:draft]);
    NSArray *all = [store allDrafts];
    CHECK([all count] == 1 && [[[all objectAtIndex:0] objectForKey:@"subject"] isEqual:@"Unsent"]);
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:
        [[store directory] stringByAppendingPathComponent:[NSString stringWithFormat:@"draft-%@.json", identifier]] error:NULL];
    CHECK(([[attrs objectForKey:NSFilePosixPermissions] intValue] & 0077) == 0);
    CHECK(![store saveDraft:[NSDictionary dictionaryWithObjectsAndKeys:@"../evil", @"id", @"x", @"body", nil]]);
    NSMutableDictionary *large = [NSMutableDictionary dictionaryWithDictionary:draft];
    body = [@"Draft" stringByPaddingToLength:110000 withString:@"é" startingAtIndex:0];
    [large setObject:[NSArray arrayWithObject:file] forKey:@"files"];
    [large setObject:body forKey:@"body"];
    [large setObject:@"unknown" forKey:@"delivery"];
    [large setObject:[NSNumber numberWithInt:42] forKey:@"caret"];
    CHECK([store saveDraft:large]);
    NSDictionary *saved = [[store allDrafts] firstObject];
    CHECK([[[saved objectForKey:@"files"] firstObject] isEqual:file]);
    CHECK([[saved objectForKey:@"body"] isEqual:body]);
    CHECK([[saved objectForKey:@"delivery"] isEqual:@"unknown"]);
    CHECK([[saved objectForKey:@"caret"] integerValue] == 42);
    CHECK([LMailDraftURL([@"lumen-draft:" stringByAppendingString:identifier]) isEqual:identifier]);
    CHECK(!LMailDraftURL(@"lumen-draft:../evil") && !LMailDraftURL(@"lumen-draft:") && !LMailDraftURL(@"mailto:a@example.invalid"));
    CHECK(!LMParsedMailtoURL([@"lumen-draft:" stringByAppendingString:identifier]));

    // Keep on Desktop shares bounded plain text and never the message markup.
    NSMutableDictionary *kept = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        @"mbox:Inbox:4", @"id", @"<one@example.invalid>", @"flagKey", @"Trail\n plan", @"title",
        @"\"Alex Morgan\" <alex@example.invalid>", @"subtitle",
        [@"First  line\n" stringByPaddingToLength:900 withString:@"x" startingAtIndex:0], @"detail",
        @"<b>secret markup</b>", @"markup", nil];
    NSDictionary *fields = LMailDesktopFields(kept, @"/mail/Inbox");
    CHECK([[fields objectForKey:@"subject"] isEqual:@"Trail plan"]);
    CHECK([[fields objectForKey:@"sender"] isEqual:@"Alex Morgan"]);
    CHECK([[fields objectForKey:@"sender_email"] isEqual:@"alex@example.invalid"]);
    CHECK([[fields objectForKey:@"thread_id"] isEqual:@"<one@example.invalid>"]);
    CHECK([[fields objectForKey:@"mailbox_path"] isEqual:@"/mail/Inbox"]);
    CHECK([[fields objectForKey:@"snippet"] hasPrefix:@"First line x"] && [[fields objectForKey:@"snippet"] length] <= 280);
    CHECK([fields count] == 6 && [[fields description] rangeOfString:@"markup"].location == NSNotFound);
    [kept setObject:@"conversation" forKey:@"thread"];
    CHECK([[LMailDesktopFields(kept, nil) objectForKey:@"thread_id"] isEqual:@"conversation"]);
    [kept removeObjectForKey:@"thread"];
    [kept setObject:@"idx:4" forKey:@"flagKey"];
    CHECK([[LMailDesktopFields(kept, nil) objectForKey:@"thread_id"] isEqual:@"mbox:Inbox:4"]);
    [kept setObject:[NSNumber numberWithBool:YES] forKey:@"restricted"];
    CHECK(!LMailDesktopFields(kept, nil) && !LMailDesktopFields(nil, nil));

    LMailDraftStore *blocked = [[LMailDraftStore alloc] initWithDirectory:first];
    CHECK(![blocked saveDraft:large]);
    CHECK(![blocked removeDraftWithIdentifier:identifier]);
    [blocked release];
    [store saveDraft:[NSDictionary dictionaryWithObjectsAndKeys:identifier, @"id", @"", @"to", @"", @"subject", @"  ", @"body", nil]];
    CHECK([[store allDrafts] count] == 0);
    [store release];

    NSString *mboxDir = [dir stringByAppendingPathComponent:@"Mailboxes"];
    CHECK([LMailMboxStore prepareDirectory:mboxDir seedDirectory:nil]);
    for (NSString *box in [LMailMboxStore standardFolderNames]) {
        CHECK([[NSFileManager defaultManager] fileExistsAtPath:[mboxDir stringByAppendingPathComponent:box]]);
    }
    NSString *sampleMbox =
        @"From ella@example.invalid Thu Oct 15 07:03:00 2026\n"
        "From: =?UTF-8?Q?Ella_Caf=C3=A9?= <ella@example.invalid>\n"
        "To: Alex <alex@example.invalid>\n"
        "Subject: Older message\n"
        "Date: Thu, 15 Oct 2026 07:03:00 +0000\n"
        "Message-ID: <m-old@example.invalid>\n"
        "Status: RO\n"
        "X-Status: F\n"
        "\n"
        "First body line.\n"
        "\n"
        "From ada@example.invalid Thu Oct 15 14:05:00 2026\n"
        "From: Ada Moore <ada@example.invalid>\n"
        "To: Alex <alex@example.invalid>\n"
        "Subject: =?UTF-8?B?QSBwYWxldHRlIGZvciBBZnRlcmdsb3c=?=\n"
        "Date: Thu, 15 Oct 2026 14:05:00 +0000\n"
        "Message-ID: <m-new@example.invalid>\n"
        "MIME-Version: 1.0\n"
        "Content-Type: multipart/mixed; boundary=\"B123\"\n"
        "\n"
        "--B123\n"
        "Content-Type: text/plain; charset=utf-8\n"
        "Content-Transfer-Encoding: quoted-printable\n"
        "\n"
        "Apricot shade=20and=0Aindigo hills.\n"
        "--B123\n"
        "Content-Type: text/plain; name=\"notes.txt\"\n"
        "Content-Disposition: attachment; filename=\"notes.txt\"\n"
        "Content-Transfer-Encoding: base64\n"
        "\n"
        "SGVsbG8gd29ybGQ=\n"
        "--B123--\n";
    CHECK([sampleMbox writeToFile:[mboxDir stringByAppendingPathComponent:@"Inbox"]
                       atomically:YES encoding:NSUTF8StringEncoding error:NULL]);

    LMailMboxStore *mbox = [[LMailMboxStore alloc] initWithDirectory:mboxDir accountName:@"Local"];
    CHECK([[mbox sources] count] == 7);
    NSDictionary *listed = [mbox listFolder:@"Inbox" query:nil offset:0 limit:50];
    NSArray *mrows = [listed objectForKey:@"rows"];
    CHECK([mrows count] == 2);
    NSDictionary *firstMsg = [mrows objectAtIndex:0];
    NSDictionary *secondMsg = [mrows objectAtIndex:1];
    CHECK([[firstMsg objectForKey:@"title"] isEqual:@"A palette for Afterglow"]);
    CHECK(LMailBool([firstMsg objectForKey:@"unread"]) == YES);
    CHECK(LMailBool([firstMsg objectForKey:@"star"]) == NO);
    CHECK([[firstMsg objectForKey:@"detail"] rangeOfString:@"Apricot shade and\nindigo hills."].location != NSNotFound);
    CHECK([[firstMsg objectForKey:@"attachments"] count] == 1);
    CHECK([[secondMsg objectForKey:@"subtitle"] hasPrefix:@"Ella Café"]);
    CHECK(LMailBool([secondMsg objectForKey:@"unread"]) == NO);
    CHECK(LMailBool([secondMsg objectForKey:@"star"]) == YES);

    NSDictionary *filtered = [mbox listFolder:@"Inbox" query:@"palette" offset:0 limit:50];
    CHECK([[filtered objectForKey:@"rows"] count] == 1);
    NSString *attName = nil;
    NSData *attData = [mbox attachmentDataForSource:@"mbox:Inbox" id:[firstMsg objectForKey:@"id"] part:@"p0" name:&attName];
    CHECK([attName isEqual:@"notes.txt"]);
    CHECK([[[[NSString alloc] initWithData:attData encoding:NSUTF8StringEncoding] autorelease] isEqual:@"Hello world"]);

    // Citations: a row id, a Message-ID, a moved row and a subject alone.
    NSString *letters = @"From a@example.com Mon Dec 14 10:00:00 2026\nMessage-ID: <one@example.com>\nSubject: Lunch\n\nNoon.\n"
        "From the desk of nobody in particular\n\n"
        "From b@example.com Mon Dec 14 11:00:00 2026\nMessage-ID: <two@example.com>\nSubject: Lunch plans\n\nOne.\n";
    CHECK([letters writeToFile:[mboxDir stringByAppendingPathComponent:@"Team: news.mbox"]
                    atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    #define FOUND(i, f, s) [[mbox rowMatchingID:i folder:f subject:s] objectForKey:@"id"]
    CHECK([FOUND(@"mbox:Team: news.mbox:1", nil, nil) isEqual:@"mbox:Team: news.mbox:1"]);
    CHECK([FOUND(@"mbox:Team: news:1", nil, nil) isEqual:@"mbox:Team: news.mbox:1"]);
    CHECK([FOUND(@"mbox:Team: news.mbox:0", nil, @"lunch  PLANS") isEqual:@"mbox:Team: news.mbox:1"]);
    CHECK([FOUND(@"mbox:Team: news.mbox:0", nil, @"Gone") isEqual:@"mbox:Team: news.mbox:0"]);
    // The message was filed in another folder, and its old position holds a different one.
    CHECK([FOUND(@"mbox:Team: news.mbox:0", nil, [firstMsg objectForKey:@"title"]) isEqual:[firstMsg objectForKey:@"id"]]);
    CHECK([FOUND(@"two@example.com", nil, nil) isEqual:@"mbox:Team: news.mbox:1"]);
    CHECK([FOUND(@"<one@example.com>", @"Inbox", nil) isEqual:@"mbox:Team: news.mbox:0"]);
    CHECK([FOUND(@"lunch", nil, @"lunch") isEqual:@"mbox:Team: news.mbox:0"]);
    CHECK([FOUND(nil, nil, @"unch pla") isEqual:@"mbox:Team: news.mbox:1"]);
    CHECK([FOUND(nil, nil, @"palette for") isEqual:[firstMsg objectForKey:@"id"]]);
    CHECK([mbox rowMatchingID:@"mbox:Nowhere:0" folder:nil subject:nil] == nil);
    CHECK([mbox rowMatchingID:nil folder:nil subject:nil] == nil);
    CHECK([[NSFileManager defaultManager] removeItemAtPath:[mboxDir stringByAppendingPathComponent:@"Team: news.mbox"] error:NULL]);

    CHECK([mbox setFlag:@"star" forSource:@"mbox:Inbox" id:[firstMsg objectForKey:@"id"]]);
    CHECK([mbox setFlag:@"read" forSource:@"mbox:Inbox" id:[firstMsg objectForKey:@"id"]]);
    [mbox release];

    LMailMboxStore *reloaded = [[LMailMboxStore alloc] initWithDirectory:mboxDir accountName:@"Local"];
    NSArray *rrows = [[reloaded listFolder:@"Inbox" query:nil offset:0 limit:50] objectForKey:@"rows"];
    CHECK(LMailBool([[rrows objectAtIndex:0] objectForKey:@"star"]) == YES);
    CHECK(LMailBool([[rrows objectAtIndex:0] objectForKey:@"unread"]) == NO);
    chmod([mboxDir fileSystemRepresentation], 0555);
    CHECK([reloaded setFlag:@"unstar" forSource:@"mbox:Inbox" id:[[rrows objectAtIndex:0] objectForKey:@"id"]]);
    NSArray *roRows = [[reloaded listFolder:@"Inbox" query:nil offset:0 limit:50] objectForKey:@"rows"];
    CHECK(LMailBool([[roRows objectAtIndex:0] objectForKey:@"star"]) == NO);
    chmod([mboxDir fileSystemRepresentation], 0755);
    [reloaded release];

    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];

    if (failures) fprintf(stderr, "%d check(s) failed\n", failures);
    else printf("LMailCore: all checks passed\n");
    [pool drain];
    return failures ? 1 : 0;
}
