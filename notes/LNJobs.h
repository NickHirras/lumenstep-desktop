// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once
#import <AppKit/AppKit.h>

// Call on the main thread with immutable revisions. The owner receives
// -jobMessage: on the main thread. Only the selection is rendered. The source
// supplies a target ID and revision for a proposal if it is already shared.
// Actions: ask, diagram, checklist, summarize, transcribe, wireframe.
void LNShareSelection(NSDictionary *selection, NSDictionary *source, NSString *action, id owner);
// Stage a PNG, even for text. Include only handwriting the writer reviewed in question.
void LNAskInk(NSDictionary *selection, NSDictionary *source, NSString *question, id owner);
void LNCreateWithAssistant(id owner);
void LNExportNote(NSDictionary *note, NSString *format, NSWindow *window, id owner);
