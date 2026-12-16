// SPDX-License-Identifier: GPL-2.0-or-later
#import "LESpeller.h"
#include <aspell.h>

// Debian's GSspell service needs a registered AmericanEnglish locale even
// when the GUI language is English. Use its local dictionary engine directly.
static AspellSpeller *dictionary(void)
{
    static AspellSpeller *speller;
    static BOOL tried;
    if (!tried) {
        tried = YES;
        AspellConfig *config = new_aspell_config();
        aspell_config_replace(config, "encoding", "utf-8");
        aspell_config_replace(config, "lang", "en_US");
        AspellCanHaveError *result = new_aspell_speller(config);
        delete_aspell_config(config);
        if (aspell_error_number(result)) {
            NSLog(@"Cannot load spelling dictionary: %s", aspell_error_message(result));
            delete_aspell_can_have_error(result);
        } else {
            speller = to_aspell_speller(result);
        }
    }
    return speller;
}

enum { MaxWord = 96 };

BOOL LEMisspelled(NSString *word)
{
    if (![word length] || [word length] > MaxWord || !dictionary()) return NO;
    const char *utf8 = [word UTF8String];
    return utf8 && aspell_speller_check(dictionary(), utf8, -1) == 0;
}

NSArray *LESuggestions(NSString *word)
{
    NSMutableArray *values = [NSMutableArray array];
    if (!LEMisspelled(word)) return values;
    const AspellWordList *words = aspell_speller_suggest(dictionary(), [word UTF8String], -1);
    if (!words) return values;
    AspellStringEnumeration *it = aspell_word_list_elements(words);
    const char *value;
    while ([values count] < 6 && (value = aspell_string_enumeration_next(it))) {
        NSString *suggestion = [NSString stringWithUTF8String:value];
        if (suggestion) [values addObject:suggestion];
    }
    delete_aspell_string_enumeration(it);
    return values;
}

static BOOL letter(NSString *text, NSUInteger index)
{
    return [[NSCharacterSet letterCharacterSet] characterIsMember:[text characterAtIndex:index]];
}

static BOOL wordCharacter(NSString *text, NSUInteger index)
{
    unichar c = [text characterAtIndex:index];
    if (c == '\'' || c == 0x2019)
        return index && index + 1 < [text length] && letter(text, index - 1) && letter(text, index + 1);
    return letter(text, index) || [[NSCharacterSet nonBaseCharacterSet] characterIsMember:c];
}

NSRange LEWordAt(NSString *text, NSUInteger offset)
{
    NSUInteger start = offset, end = offset;
    if (offset <= [text length]) {
        while (start && end - start <= MaxWord && wordCharacter(text, start - 1)) --start;
        while (end < [text length] && end - start <= MaxWord && wordCharacter(text, end)) ++end;
        if (end > start && end - start <= MaxWord) return NSMakeRange(start, end - start);
    }
    return NSMakeRange(NSNotFound, 0);
}

void LESpellHighlight(NSLayoutManager *layout, NSRange visible, BOOL enabled)
{
    NSString *text = [[layout textStorage] string];
    visible = NSIntersectionRange(visible, NSMakeRange(0, [text length]));
    if (!visible.length) return;
    [layout removeTemporaryAttribute:NSSpellingStateAttributeName forCharacterRange:visible];
    if (!enabled || !dictionary()) return;

    NSNumber *miss = [NSNumber numberWithUnsignedInt:NSSpellingStateSpellingFlag];
    NSUInteger end = NSMaxRange(visible);
    for (NSUInteger i = visible.location; i < end;) {
        if (!wordCharacter(text, i)) { ++i; continue; }
        NSRange word = LEWordAt(text, i);
        if (!word.length) {
            // Skip an oversized token without repeatedly walking its prefix.
            do ++i; while (i < end && wordCharacter(text, i));
            continue;
        }
        if (LEMisspelled([text substringWithRange:word]))
            [layout addTemporaryAttribute:NSSpellingStateAttributeName value:miss
                        forCharacterRange:NSIntersectionRange(word, visible)];
        i = NSMaxRange(word);
    }
}
