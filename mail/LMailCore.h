// SPDX-License-Identifier: GPL-2.0-or-later
// Pure mail helpers shared by LumenMail and its headless tests: address and
// message validation, reply text, safe attachment names and draft recovery.
#import <Foundation/Foundation.h>

// Dictionary values from the account service may be NSNull or numbers.
NSString *LMailString(id value);
BOOL LMailBool(id value);
long long LMailNumber(id value);

// "Name <a@b.example>" -> "Name"; a bare address stays as is.
NSString *LMailDisplayName(NSString *sender);
// Bare address from "Name <a@b.example>" or "a@b.example", nil when invalid or
// when the field holds more than one recipient. *problem receives a sentence.
NSString *LMailRecipient(NSString *field, NSString **problem);
// Every address in a field, without repeats. Nil when one of them is wrong, or
// without the wrong ones when nobody asks about a problem.
NSArray *LMailRecipients(NSString *field, NSString **problem);
// Same rules as google/model.py. Returns nil when the message may be sent,
// else a human sentence. *message receives "to", "cc", "bcc", "subject" and "body".
NSString *LMailPrepareSend(NSString *to, NSString *cc, NSString *bcc, NSString *subject, NSString *body,
                           NSDictionary **message);
NSString *LMailSize(long long bytes);
NSString *LMailReplySubject(NSString *subject);
NSString *LMailForwardSubject(NSString *subject);
NSString *LMailQuote(NSString *body, NSString *sender, NSString *date);
NSString *LMailForwardBody(NSString *body, NSString *sender, NSString *subject, NSString *date);
// One line of body text for list previews.
NSString *LMailCollapse(NSString *text);
// Plain-text fields that Keep on Desktop shares for one message, or nil when
// there is no message or its account restricts it. Never includes HTML.
NSDictionary *LMailDesktopFields(NSDictionary *row, NSString *mailboxPath);
// A private Notes link contains only the subject and an exact message key.
NSDictionary *LMailNotesReference(NSDictionary *row, BOOL local);
// Bounded private copy. A missing data field marks a failed import.
NSDictionary *LMailImportFile(NSString *path, NSUInteger remaining);

// A file name that cannot escape a directory or hide itself.
NSString *LMailSafeFilename(NSString *name);
NSString *LMailSaveAttachment(NSString *directory, NSString *name, NSData *data);
NSData *LMailDecodeBase64(NSString *text);
// The person's home directory: $HOME when it is set, else the account's.
NSString *LMailHome(void);
// Statuses from the account service that mean the write did not go through.
BOOL LMailStatusFailed(NSString *status);
// Parse an RFC 6068 mailto: URI into keys "to", "cc", "bcc", "subject", "body",
// or return nil when rawURL is not a mailto: URI. Strictly ignores attach/unsafe headers.
NSDictionary *LMParsedMailtoURL(NSString *rawURL);
// The identifier in a lumen-draft: address, or nil when it is not one.
NSString *LMailDraftURL(NSString *url);

// Smart search & date helpers shared by LumenMail, Local Mail, and core-test.
NSDictionary *LMailParseDatePhrase(NSString *text, NSDate *referenceDate);
NSString *LMailSerializeSearchQuery(NSArray *tokens, NSString *freeText);
NSDictionary *LMailAutoTokenFromInput(NSString *input, NSString **remainder);
BOOL LMailRowMatchesQuery(NSDictionary *row, NSString *query);

// Unsent messages are kept as private JSON files so that a crash, a closed
// window or a failed send never loses what the person typed.
@interface LMailDraftStore : NSObject {
    NSString *directory;
}
+ (NSString *)defaultDirectory;
+ (NSString *)newIdentifier;
- (id)initWithDirectory:(NSString *)path;
- (NSString *)directory;
// Newest first. Each draft: id, source, from, to, subject, body, updated.
- (NSArray *)allDrafts;
- (BOOL)saveDraft:(NSDictionary *)draft;
// The entry as written, so a caller need not read every draft again.
- (BOOL)saveDraft:(NSDictionary *)draft entry:(NSDictionary **)entry;
// A discarded draft stays on disk for 30 days, out of allDrafts. Newest first.
- (BOOL)discardDraftWithIdentifier:(NSString *)identifier;
- (BOOL)restoreDraftWithIdentifier:(NSString *)identifier;
- (NSArray *)discardedIdentifiers;
- (BOOL)removeDraftWithIdentifier:(NSString *)identifier;
@end

// Local mbox directory reader with sidecar Seen/Flagged persistence.
@interface LMailMboxStore : NSObject {
    NSString *directory;
    NSString *accountName;
    NSMutableDictionary *flagsByFolder;
    NSMutableDictionary *folderCache;
    NSMutableDictionary *partRanges;
}
+ (NSArray *)standardFolderNames;
+ (BOOL)prepareDirectory:(NSString *)dir seedDirectory:(NSString *)seedDir;
- (id)initWithDirectory:(NSString *)path accountName:(NSString *)account;
- (NSString *)directory;
- (NSString *)accountName;
- (void)reload;
- (NSArray *)sources;
- (NSDictionary *)listFolder:(NSString *)folderName query:(NSString *)query
                      offset:(NSUInteger)offset limit:(NSUInteger)limit;
- (NSDictionary *)messageWithSource:(NSString *)sourceId id:(NSString *)msgId format:(NSString *)format;
// One row for a citation. The identifier is a row id or a Message-ID. A row id
// counts positions in its file, so the subject corrects one that has moved.
// Without either, the subject alone is searched, in the given folder first.
- (NSDictionary *)rowMatchingID:(NSString *)identifier folder:(NSString *)folder subject:(NSString *)subject;
- (BOOL)setFlag:(NSString *)action forSource:(NSString *)sourceId id:(NSString *)msgId;
- (NSData *)attachmentDataForSource:(NSString *)sourceId id:(NSString *)msgId
                               part:(NSString *)partId name:(NSString **)outName;
@end
