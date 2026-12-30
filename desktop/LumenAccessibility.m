// SPDX-License-Identifier: GPL-2.0-or-later
// AppKit owns the UI. ATK supplies the Linux accessibility interfaces and
// libatk-bridge handles registration, client caches and AT-SPI wire events.
#import "../kit/LumenAccessibleCollection.h"
#import <GNUstepGUI/GSTheme.h>
#include <atk/atk.h>
#include <atk-bridge.h>

@interface NSObject (LumenInput)
- (void)lumenNoteInputInWindow:(NSWindow *)window;
@end

@interface NSView (LumenAccessible)
- (NSString *)accessibilityLabel;
- (NSString *)accessibilityHelp;
- (NSString *)accessibilityRole;
- (id)accessibilityValue;
- (BOOL)accessibilityPerformPress;
- (BOOL)accessibilitySelected;
- (BOOL)accessibilityExpanded;
- (BOOL)accessibilityRequired;
- (double)lumenAccessibilityStep;
- (BOOL)lumenAccessibilitySetValue:(double)value;
@end

// Parents own their children. Keep the reverse link weak, and disconnect
// removed objects immediately, even if an AT-SPI client still references one.
typedef struct LMNode {
    AtkObject base;
    id target;
    struct LMNode *parent;
    GPtrArray *children;
    AtkStateSet *states;
    gint itemIndex; // -1 for real views
    NSString *snapshot;
    gunichar *characters;
    gint length, start, end, caret;
} LMNode;
typedef AtkObjectClass LMNodeClass;
static LMNode *root, *focusedNode, *nextFocus;
static BOOL treeRequested;
static void ensureTree(void);
static void scheduleUpdate(void);
static NSInteger focusedWindow = -1;
static BOOL activeWindow(NSWindow *window) {
    return [window isKeyWindow] && (focusedWindow == -1 || [window windowNumber] == focusedWindow);
}
static void componentInterface(AtkComponentIface *iface);
static void actionInterface(AtkActionIface *iface);
static void textInterface(AtkTextIface *iface);
G_DEFINE_TYPE_WITH_CODE(LMNode, lm_node, ATK_TYPE_OBJECT,
                        G_IMPLEMENT_INTERFACE(ATK_TYPE_COMPONENT, componentInterface))

// Advertise only the interfaces that the backing object implements.
typedef LMNode LMPressNode;
typedef LMNodeClass LMPressNodeClass;
G_DEFINE_TYPE_WITH_CODE(LMPressNode, lm_press_node, lm_node_get_type(),
                        G_IMPLEMENT_INTERFACE(ATK_TYPE_ACTION, actionInterface))
static void lm_press_node_class_init(LMPressNodeClass *klass) {}
static void lm_press_node_init(LMPressNode *node) {}

typedef LMNode LMTextNode;
typedef LMNodeClass LMTextNodeClass;
G_DEFINE_TYPE_WITH_CODE(LMTextNode, lm_text_node, lm_node_get_type(),
                        G_IMPLEMENT_INTERFACE(ATK_TYPE_TEXT, textInterface))
static void lm_text_node_class_init(LMTextNodeClass *klass) {}
static void lm_text_node_init(LMTextNode *node) {}

typedef LMNode LMFrameNode;
typedef LMNodeClass LMFrameNodeClass;
G_DEFINE_TYPE_WITH_CODE(LMFrameNode, lm_frame_node, lm_node_get_type(),
                        G_IMPLEMENT_INTERFACE(ATK_TYPE_WINDOW, NULL))
static void lm_frame_node_class_init(LMFrameNodeClass *klass) {}
static void lm_frame_node_init(LMFrameNode *node) {}

// Keep ordinary subviews in children. Prepend a virtual range to the ATK
// child indices without allocating an ATK object for every model item.
typedef struct {
    LMNode node;
    NSArray *ids; // nil for ordinary tables
    NSIndexSet *selection;
    GHashTable *items; // materialized index -> owned LMNode
    gint count;
} LMCollection;
typedef LMNodeClass LMCollectionClass;
static void selectionInterface(AtkSelectionIface *iface);
G_DEFINE_TYPE_WITH_CODE(LMCollection, lm_collection, lm_node_get_type(),
                        G_IMPLEMENT_INTERFACE(ATK_TYPE_SELECTION, selectionInterface))
static void collectionFinalize(GObject *obj) {
    LMCollection *c = (LMCollection *)obj;
    [c->ids release];
    [c->selection release];
    g_hash_table_unref(c->items);
    G_OBJECT_CLASS(lm_collection_parent_class)->finalize(obj);
}
static void lm_collection_class_init(LMCollectionClass *klass) {
    G_OBJECT_CLASS(klass)->finalize = collectionFinalize;
}
static void lm_collection_init(LMCollection *c) {
    c->items = g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL, g_object_unref);
}
static gint virtualCount(LMNode *node) {
    return ATK_IS_SELECTION(node) ? ((LMCollection *)node)->count : 0;
}
static LMNode *itemAt(LMCollection *c, gint i);
static BOOL itemEnabled(LMNode *item);
static BOOL itemCommand(LMNode *item, BOOL activate);
static BOOL collectionAvailable(id view);
static NSRect itemFrame(LMNode *item);
static void detach(LMNode *node);

static AtkObject *parentOf(AtkObject *obj) { return (AtkObject *)((LMNode *)obj)->parent; }
static gint childCount(AtkObject *obj) {
    if ((LMNode *)obj == root) ensureTree();
    return virtualCount((LMNode *)obj) + ((LMNode *)obj)->children->len;
}
static AtkObject *childAt(AtkObject *obj, gint i) {
    if ((LMNode *)obj == root) ensureTree();
    gint offset = virtualCount((LMNode *)obj);
    if (i < 0) return NULL;
    if (i < offset) {
        LMNode *item = itemAt((LMCollection *)obj, i);
        return item ? g_object_ref(ATK_OBJECT(item)) : NULL;
    }
    i -= offset;
    GPtrArray *a = ((LMNode *)obj)->children;
    return i >= 0 && i < a->len ? g_object_ref(a->pdata[i]) : NULL;
}
static gint indexInParent(AtkObject *obj) {
    LMNode *parent = ((LMNode *)obj)->parent;
    if (parent && ((LMNode *)obj)->itemIndex >= 0) return ((LMNode *)obj)->itemIndex;
    guint index;
    return parent && g_ptr_array_find(parent->children, obj, &index) ? virtualCount(parent) + (gint)index : -1;
}
static AtkStateSet *stateSet(AtkObject *obj) {
    AtkStateSet *states = ((LMNode *)obj)->states;
    return atk_state_set_or_sets(states, states) ?: atk_state_set_new();
}
static void finalize(GObject *obj) {
    LMNode *node = (LMNode *)obj;
    g_ptr_array_unref(node->children);
    g_object_unref(node->states);
    [node->target release];
    [node->snapshot release];
    g_free(node->characters);
    G_OBJECT_CLASS(lm_node_parent_class)->finalize(obj);
}
static void lm_node_class_init(LMNodeClass *klass) {
    G_OBJECT_CLASS(klass)->finalize = finalize;
    klass->get_parent = parentOf;
    klass->get_n_children = childCount;
    klass->ref_child = childAt;
    klass->get_index_in_parent = indexInParent;
    klass->ref_state_set = stateSet;
}
static void lm_node_init(LMNode *node) {
    node->itemIndex = -1;
    node->states = atk_state_set_new();
    node->children = g_ptr_array_new_with_free_func(g_object_unref);
}
static void state(LMNode *node, AtkStateType type, BOOL on) {
    gboolean changed = on ? atk_state_set_add_state(node->states, type)
                          : atk_state_set_remove_state(node->states, type);
    if (!changed) return;
    atk_object_notify_state_change(ATK_OBJECT(node), type, on);
    if (type == ATK_STATE_ACTIVE && ATK_IS_WINDOW(node))
        g_signal_emit_by_name(node, on ? "activate" : "deactivate");
}

static BOOL enabled(id view) {
    return ![view respondsToSelector:@selector(isEnabled)] || [view isEnabled];
}
static BOOL customCollection(id v);
static BOOL isMenu(id v) {
    return [v respondsToSelector:@selector(lumenAccessibilityMenuItemAtIndex:)] && customCollection(v);
}
// Open menus lie over the whole window, outside any sheet. The theme's overlay
// holds one pane per column. A choice list is its own overlay.
static NSView *openMenu(NSWindow *window) {
    NSView *overlay = [[[window contentView] subviews] lastObject];
    return isMenu(overlay) || ([[overlay subviews] count] && isMenu([[overlay subviews] objectAtIndex:0])) ? overlay : nil;
}
static NSView *activeSheet(NSWindow *window) {
    // LumenKit review sheets are child views inside their owner window.
    id responder = [window firstResponder];
    if ([responder respondsToSelector:@selector(lumenAccessibilityMenuOwner)])
        responder = [responder lumenAccessibilityMenuOwner];
    if (![responder isKindOfClass:[NSView class]]) return nil;
    for (NSView *view = responder; view; view = [view superview])
        if ([view respondsToSelector:@selector(accessibilityRole)] &&
            [[view accessibilityRole] isEqual:NSAccessibilitySheetRole]) return view;
    return nil;
}
static BOOL available(NSView *view) {
    NSWindow *window = [view window];
    NSView *sheet = activeSheet(window);
    return [window isVisible] && ![view isHiddenOrHasHiddenAncestor] && enabled(view) &&
           (!sheet || [view isDescendantOf:sheet] || isMenu(view)) &&
           (![NSApp modalWindow] || [NSApp modalWindow] == window) && ![window attachedSheet];
}
// An action asked for over the accessibility bus is its person's input, and comes with no key or
// pointer event. The theme keeps when each window was last used: see lmNoteInput in theme/Lumen.m.
static void used(id target) {
    NSWindow *window = [target isKindOfClass:[NSWindow class]] ? target :
                       [target isKindOfClass:[NSView class]] ? [target window] : nil;
    GSTheme *theme = [GSTheme theme];
    if (window && [theme respondsToSelector:@selector(lumenNoteInputInWindow:)])
        [(id)theme lumenNoteInputInWindow:window];
}
static gboolean focus(AtkComponent *component) {
    if (((LMNode *)component)->itemIndex >= 0) return itemCommand((LMNode *)component, NO);
    id view = ((LMNode *)component)->target;
    if (![view isKindOfClass:[NSView class]] || !available(view) || !activeWindow([view window])) return FALSE;
    used(view);
    BOOL focused = [[view window] makeFirstResponder:view];
    scheduleUpdate();
    return focused;
}
static NSRect windowRect(id target) {
    if ([target isKindOfClass:[NSWindow class]]) return (NSRect){NSZeroPoint, [target frame].size};
    if ([target isKindOfClass:[NSView class]]) return [target convertRect:[target bounds] toView:nil];
    return NSZeroRect;
}
static void extents(AtkComponent *component, gint *x, gint *y, gint *w, gint *h, AtkCoordType coords) {
    LMNode *node = (LMNode *)component;
    id target = node->target;
    NSWindow *window = [target isKindOfClass:[NSWindow class]] ? target :
                       [target isKindOfClass:[NSView class]] ? [target window] : nil;
    NSRect r = windowRect(target), bounds = windowRect(window);
    if (node->itemIndex >= 0) {
        NSRect frame = itemFrame(node);
        if (NSIsEmptyRect(frame)) {
            *x = *y = *w = *h = 0;
            return;
        }
        r = [target convertRect:frame toView:nil];
    }
    if (coords == ATK_XY_PARENT && node->parent) bounds = windowRect(node->parent->target);
    if (coords == ATK_XY_SCREEN && window) {
        r = [window convertRectToScreen:r];
        bounds = [[NSScreen mainScreen] frame];
    }
    *x = NSMinX(r) - NSMinX(bounds);
    *y = NSMaxY(bounds) - NSMaxY(r);
    *w = NSWidth(r);
    *h = NSHeight(r);
}
static void componentInterface(AtkComponentIface *iface) {
    iface->grab_focus = focus;
    iface->get_extents = extents;
}
// Sliders opt in when the owner has an explicit commit path and a step.
// Reading a moving playhead is pull-only, without an announcement per frame.
static void sliderInterface(AtkValueIface *iface);
typedef LMNode LMSliderNode;
typedef LMNodeClass LMSliderNodeClass;
G_DEFINE_TYPE_WITH_CODE(LMSliderNode, lm_slider_node, lm_node_get_type(),
                        G_IMPLEMENT_INTERFACE(ATK_TYPE_VALUE, sliderInterface)
                        G_IMPLEMENT_INTERFACE(ATK_TYPE_ACTION, actionInterface))
static void lm_slider_node_class_init(LMSliderNodeClass *klass) {}
static void lm_slider_node_init(LMSliderNode *node) {}

static void readSlider(AtkValue *value, gdouble *number, gchar **text) {
    NSSlider *slider = ((LMNode *)value)->target;
    if (number) *number = [slider doubleValue];
    if (text) *text = g_strdup([[[slider accessibilityValue] description] UTF8String]);
}
static AtkRange *sliderRange(AtkValue *value) {
    NSSlider *slider = ((LMNode *)value)->target;
    return atk_range_new([slider minValue], [slider maxValue], NULL);
}
static gdouble sliderStep(AtkValue *value) {
    return [((LMNode *)value)->target lumenAccessibilityStep];
}
static void setSlider(AtkValue *value, gdouble number) {
    NSSlider *slider = ((LMNode *)value)->target;
    used(slider);
    if (available(slider) && [slider lumenAccessibilitySetValue:number]) scheduleUpdate();
}
static void sliderInterface(AtkValueIface *iface) {
    iface->get_value_and_text = readSlider;
    iface->get_range = sliderRange;
    iface->get_increment = sliderStep;
    iface->set_value = setSlider;
}
static gint actions(AtkAction *action) {
    LMNode *node = (LMNode *)action;
    if (node->itemIndex >= 0)
        return collectionAvailable(node->target) && itemEnabled(node) && !NSIsEmptyRect(itemFrame(node));
    if (node->target && ATK_IS_VALUE(node)) return 2;
    return node->target ? 1 : 0;
}
static const gchar *actionName(AtkAction *action, gint i) {
    if (i < 0 || i >= actions(action)) return NULL;
    if (ATK_IS_VALUE(action)) return i ? "decrement" : "increment";
    return ((LMNode *)action)->itemIndex >= 0 ? "activate" : "press";
}
static const gchar *actionKeybinding(AtkAction *action, gint i) {
    LMNode *node = (LMNode *)action;
    if (i < 0 || i >= actions(action) || node->itemIndex < 0 || !isMenu(node->target)) return NULL;
    return [node->snapshot length] ? [node->snapshot UTF8String] : NULL;
}
static gboolean press(AtkAction *action, gint i) {
    if (((LMNode *)action)->itemIndex >= 0) return !i && itemCommand((LMNode *)action, YES);
    id view = ((LMNode *)action)->target;
    if (i < 0 || i >= actions(action) || !available(view)) return FALSE;
    used(view);
    if (ATK_IS_VALUE(action)) {
        double delta = [view lumenAccessibilityStep] * (i ? -1 : 1);
        BOOL accepted = [view lumenAccessibilitySetValue:[view doubleValue] + delta];
        if (accepted) scheduleUpdate();
        return accepted;
    }
    BOOL accepted = YES;
    if ([view respondsToSelector:@selector(accessibilityPerformPress)]) accepted = [view accessibilityPerformPress];
    else [view performClick:nil];
    scheduleUpdate();
    return accepted;
}
static void actionInterface(AtkActionIface *iface) {
    iface->get_n_actions = actions;
    iface->get_name = actionName;
    iface->get_localized_name = actionName;
    iface->get_keybinding = actionKeybinding;
    iface->do_action = press;
}

// AppKit ranges are UTF-16 units. AT-SPI ranges count Unicode code points.
// Convert once per changed string, independently of caret motion and queries.
static gint offsetOf(LMNode *node, NSUInteger units) {
    gint i = 0;
    while (i < node->length && units) {
        NSUInteger size = node->characters[i] > 0xffff ? 2 : 1;
        if (units < size) break;
        units -= size;
        i++;
    }
    return i;
}
static NSUInteger unitsAt(LMNode *node, gint offset) {
    NSUInteger units = offset;
    for (gint i = 0; i < offset; i++) units += node->characters[i] > 0xffff;
    return units;
}
static gint count(AtkText *text) { return ((LMNode *)text)->length; }
static gint caret(AtkText *text) { return ((LMNode *)text)->caret; }
static gunichar character(AtkText *text, gint i) {
    return i >= 0 && i < count(text) ? ((LMNode *)text)->characters[i] : 0;
}
static gchar *substring(AtkText *text, gint start, gint end) {
    LMNode *node = (LMNode *)text;
    if (end < 0 || end > node->length) end = node->length;
    if (start < 0 || start >= end) return g_strdup("");
    return g_ucs4_to_utf8(node->characters + start, end-start, NULL, NULL, NULL);
}
static gchar *atOffset(AtkText *text, gint i, AtkTextGranularity unit, gint *start, gint *end) {
    *start = *end = CLAMP(i, 0, count(text));
    if (i < 0 || i >= count(text)) return g_strdup("");
    if (unit == ATK_TEXT_GRANULARITY_CHAR) (*end)++;
    else if (unit == ATK_TEXT_GRANULARITY_WORD) {
        gboolean word = !!g_unichar_isalnum(character(text, i));
        while (*start && !!g_unichar_isalnum(character(text, *start-1)) == word) (*start)--;
        while (*end < count(text) && !!g_unichar_isalnum(character(text, *end)) == word) (*end)++;
    } else {
        while (*start && character(text, *start-1) != '\n') (*start)--;
        while (*end < count(text) && character(text, (*end)++) != '\n') {}
    }
    return substring(text, *start, *end);
}
static gchar *boundary(AtkText *text, gint i, AtkTextBoundary b, gint *start, gint *end) {
    return atOffset(text, i, b == ATK_TEXT_BOUNDARY_CHAR ? ATK_TEXT_GRANULARITY_CHAR :
                    b <= ATK_TEXT_BOUNDARY_WORD_END ? ATK_TEXT_GRANULARITY_WORD :
                    ATK_TEXT_GRANULARITY_LINE, start, end);
}
static gint selections(AtkText *text) {
    LMNode *node = (LMNode *)text;
    return node->start != node->end;
}
static gchar *selection(AtkText *text, gint i, gint *start, gint *end) {
    LMNode *node = (LMNode *)text;
    *start = *end = 0;
    if (i || !selections(text)) return NULL;
    *start = node->start;
    *end = node->end;
    return substring(text, *start, *end);
}
static NSText *editorFor(id view) {
    return [view isKindOfClass:[NSText class]] ? view : [view currentEditor];
}
static gboolean setSelection(AtkText *text, gint i, gint start, gint end) {
    LMNode *node = (LMNode *)text;
    if (i || start < 0 || end < start || end > node->length || !available(node->target)) return FALSE;
    NSText *editor = editorFor(node->target);
    if (![editor isSelectable] || ![[editor string] isEqual:node->snapshot]) return FALSE;
    used(node->target);
    NSUInteger pos = unitsAt(node, start);
    NSRange range = NSMakeRange(pos, unitsAt(node, end)-pos);
    [editor setSelectedRange:range];
    [editor scrollRangeToVisible:range];
    scheduleUpdate();
    return NSEqualRanges([editor selectedRange], range);
}
static gboolean addSelection(AtkText *text, gint start, gint end) {
    return !selections(text) && setSelection(text, 0, start, end);
}
static gboolean setCaret(AtkText *text, gint pos) { return setSelection(text, 0, pos, pos); }
static gboolean removeSelection(AtkText *text, gint i) {
    return !i && selections(text) && setCaret(text, caret(text));
}
static void textInterface(AtkTextIface *iface) {
    iface->get_character_count = count;
    iface->get_character_at_offset = character;
    iface->get_text = substring;
    iface->get_text_at_offset = boundary;
    iface->get_string_at_offset = atOffset;
    iface->get_caret_offset = caret;
    iface->get_n_selections = selections;
    iface->get_selection = selection;
    iface->set_caret_offset = setCaret;
    iface->set_selection = setSelection;
    iface->add_selection = addSelection;
    iface->remove_selection = removeSelection;
}

static void textChange(LMNode *node, const char *signal, gint start, gint end) {
    if (start == end) return;
    gchar *delta = substring(ATK_TEXT(node), start, end);
    g_signal_emit_by_name(node, signal, start, end-start, delta);
    g_free(delta);
}
static void updateText(LMNode *node) {
    id view = node->target;
    NSText *editor = editorFor(view);
    NSString *value = editor ? [editor string] : [view stringValue];
    BOOL initial = !node->snapshot;
    BOOL changed = initial || ![node->snapshot isEqualToString:value];
    if (changed) {
        glong length;
        gunichar *chars = g_utf8_to_ucs4_fast([value UTF8String] ?: "", -1, &length);
        gint prefix = 0, oldEnd = node->length, newEnd = length;
        while (prefix < oldEnd && prefix < newEnd && node->characters[prefix] == chars[prefix]) prefix++;
        while (prefix < oldEnd && prefix < newEnd && node->characters[oldEnd-1] == chars[newEnd-1]) {
            oldEnd--;
            newEnd--;
        }
        textChange(node, "text-remove", prefix, oldEnd);
        [node->snapshot release];
        node->snapshot = [value copy];
        g_free(node->characters);
        node->characters = chars;
        node->length = length;
        if (!initial) textChange(node, "text-insert", prefix, newEnd);
    }
    NSRange range = editor ? [editor selectedRange] : NSMakeRange(0,0);
    gint start = offsetOf(node, range.location);
    gint end = range.length ? offsetOf(node, NSMaxRange(range)) : start;
    BOOL upstream = [editor isKindOfClass:[NSTextView class]] &&
                    [(NSTextView *)editor selectionAffinity] == NSSelectionAffinityUpstream;
    gint pos = upstream ? start : end;
    BOOL moved = node->caret != pos;
    BOOL selected = (node->start != node->end || start != end) && (node->start != start || node->end != end);
    node->start = start;
    node->end = end;
    node->caret = pos;
    if (moved) g_signal_emit_by_name(node, "text-caret-moved", pos);
    if (selected) g_signal_emit_by_name(node, "text-selection-changed");
}

static BOOL customCollection(id v) {
    // Allow existing bundles to implement the informal version. A partial
    // implementation cannot safely receive requests from the bridge.
    return [v respondsToSelector:@selector(lumenAccessibilityItemIDs)] &&
        [v respondsToSelector:@selector(accessibilityLabel)] &&
        [v respondsToSelector:@selector(lumenAccessibilityLabelAtIndex:)] &&
        [v respondsToSelector:@selector(lumenAccessibilityFrameAtIndex:)] &&
        [v respondsToSelector:@selector(lumenAccessibilitySelection)] &&
        [v respondsToSelector:@selector(lumenAccessibilityFocusIndex)] &&
        [v respondsToSelector:@selector(lumenAccessibilitySetSelection:)] &&
        [v respondsToSelector:@selector(lumenAccessibilityFocusAtIndex:)] &&
        [v respondsToSelector:@selector(lumenAccessibilityActivateAtIndex:)];
}
static AtkRole roleFor(id view) {
    if ([view isKindOfClass:[NSWindow class]])
        return [view isKindOfClass:[NSPanel class]] ? ATK_ROLE_DIALOG : ATK_ROLE_FRAME;
    if ([view isKindOfClass:[NSSecureTextField class]] ||
        ([view isKindOfClass:[NSControl class]] && [[view cell] isKindOfClass:[NSSecureTextFieldCell class]]))
        return ATK_ROLE_PASSWORD_TEXT;
    if ([view respondsToSelector:@selector(lumenAccessibilityStatus)]) return ATK_ROLE_STATUSBAR;
    if ([view isKindOfClass:[NSTextField class]]) return [view isEditable] ? ATK_ROLE_ENTRY : ATK_ROLE_LABEL;
    if ([view isKindOfClass:[NSText class]]) return ATK_ROLE_TEXT;
    if ([view isKindOfClass:[NSSwitch class]]) return ATK_ROLE_TOGGLE_BUTTON;
    if ([view isKindOfClass:[NSPopUpButton class]]) return ATK_ROLE_COMBO_BOX;
    if ([view isKindOfClass:[NSButton class]]) {
        NSImage *image = [view image];
        if (image && image == [NSImage imageNamed:@"NSSwitch"]) return ATK_ROLE_CHECK_BOX;
        if (image && image == [NSImage imageNamed:@"NSRadioButton"]) return ATK_ROLE_RADIO_BUTTON;
        return ATK_ROLE_PUSH_BUTTON;
    }
    if ([view isKindOfClass:[NSSlider class]]) return ATK_ROLE_SLIDER;
    if ([view respondsToSelector:@selector(accessibilityRole)] &&
        [[view accessibilityRole] isEqual:NSAccessibilityProgressIndicatorRole]) return ATK_ROLE_PROGRESS_BAR;
    if ([view respondsToSelector:@selector(accessibilityRole)] &&
        [[view accessibilityRole] isEqual:NSAccessibilityLevelIndicatorRole]) return ATK_ROLE_LEVEL_BAR;
    if (customCollection(view)) return isMenu(view) ? ATK_ROLE_MENU : ATK_ROLE_LIST_BOX;
    if ([view isKindOfClass:[NSTableView class]]) return ATK_ROLE_TABLE;
    if ([view respondsToSelector:@selector(accessibilityPerformPress)]) {
        NSString *said = [view respondsToSelector:@selector(accessibilityRole)] ? [view accessibilityRole] : nil;
        return [said isEqual:NSAccessibilityLinkRole] ? ATK_ROLE_LINK
            : [said isEqual:NSAccessibilityImageRole] ? ATK_ROLE_IMAGE : ATK_ROLE_PUSH_BUTTON;
    }
    if ([view respondsToSelector:@selector(accessibilityRole)] &&
        [[view accessibilityRole] isEqual:NSAccessibilitySheetRole]) return ATK_ROLE_DIALOG;
    if ([view respondsToSelector:@selector(accessibilityLabel)]) return ATK_ROLE_PANEL;
    return ATK_ROLE_UNKNOWN;
}
static GType typeFor(id target, AtkRole role) {
    if ([target isKindOfClass:[NSWindow class]]) return lm_frame_node_get_type();
    if (role == ATK_ROLE_PASSWORD_TEXT) return lm_node_get_type();
    if (role == ATK_ROLE_SLIDER && [target respondsToSelector:@selector(lumenAccessibilityStep)] &&
        [target respondsToSelector:@selector(lumenAccessibilitySetValue:)] &&
        [target respondsToSelector:@selector(accessibilityValue)]) return lm_slider_node_get_type();
    if (role == ATK_ROLE_LIST_BOX || role == ATK_ROLE_MENU || (role == ATK_ROLE_TABLE && [target isMemberOfClass:[NSTableView class]]))
        return lm_collection_get_type();
    if (role == ATK_ROLE_TEXT || role == ATK_ROLE_ENTRY || role == ATK_ROLE_LABEL) return lm_text_node_get_type();
    if ([target isKindOfClass:[NSButton class]] || [target respondsToSelector:@selector(accessibilityPerformPress)])
        return lm_press_node_get_type();
    return lm_node_get_type();
}
static void describe(LMNode *node, NSString *name, NSString *help) {
    AtkObject *obj = ATK_OBJECT(node);
    const char *label = [name UTF8String] ?: "", *description = [help UTF8String] ?: "";
    if (g_strcmp0(atk_object_get_name(obj), label)) atk_object_set_name(obj, label);
    if (g_strcmp0(atk_object_get_description(obj), description)) atk_object_set_description(obj, description);
}

// An ordinary NSTableView has no stable model keys or safe way to synthesize
// clickedRow. Read only plain, displayed text cells. Never stringify a model
// object, inspect hidden columns, or dispatch an arbitrary doubleAction.
static NSString *tableLabel(NSTableView *table, NSInteger row) {
    NSMutableArray *values = [NSMutableArray array];
    // GNUstep's preparedCellAtColumn:row: can still contain the last
    // painted row. Accept literal text only where no delegate, formatter
    // or custom drawing can mask or replace the data source value.
    id source = [table dataSource], delegate = [table delegate];
    if (![source respondsToSelector:@selector(tableView:objectValueForTableColumn:row:)] ||
        [delegate respondsToSelector:@selector(tableView:willDisplayCell:forTableColumn:row:)] ||
        [delegate respondsToSelector:@selector(tableView:dataCellForTableColumn:row:)] ||
        [delegate respondsToSelector:@selector(tableView:viewForTableColumn:row:)]) return @"";
    for (NSTableColumn *column in [table tableColumns]) {
        if ([column isHidden] || [column width] <= 0) continue;
        NSCell *cell = [column dataCellForRow:row];
        if (![cell isMemberOfClass:[NSTextFieldCell class]] || [cell formatter]) continue;
        id text = [source tableView:table objectValueForTableColumn:column row:row];
        if ([text isKindOfClass:[NSString class]] && [text length]) [values addObject:text];
    }
    return [values componentsJoinedByString:@", "];
}
static BOOL multiple(id v) {
    if (!customCollection(v)) return [v allowsMultipleSelection];
    return ![v respondsToSelector:@selector(lumenAccessibilityAllowsMultipleSelection)] ||
           [v lumenAccessibilityAllowsMultipleSelection];
}
static NSIndexSet *selectedIndexes(id v) {
    return customCollection(v) ? [v lumenAccessibilitySelection] : [v selectedRowIndexes];
}
static BOOL currentModel(LMCollection *c) {
    id v = c->node.target;
    if (!v) return NO;
    if (!c->ids) return [v numberOfRows] == c->count;
    NSArray *ids = [v lumenAccessibilityItemIDs];
    return ids == c->ids || [ids isEqualToArray:c->ids];
}
static BOOL currentItem(LMNode *item) {
    LMCollection *c = (LMCollection *)item->parent;
    if (!c || item->itemIndex < 0 || item->itemIndex >= c->count) return NO;
    id v = item->target;
    if (!c->ids) return item->itemIndex < [v numberOfRows] &&
        [item->snapshot isEqual:tableLabel(v, item->itemIndex)];
    NSArray *ids = [v lumenAccessibilityItemIDs];
    return item->itemIndex < [ids count] &&
        [[ids objectAtIndex:item->itemIndex] isEqual:[c->ids objectAtIndex:item->itemIndex]];
}
static NSRect visibleFrame(LMNode *item) {
    id v = item->target;
    NSRect frame = customCollection(v) ? [v lumenAccessibilityFrameAtIndex:item->itemIndex]
                                       : [v rectOfRow:item->itemIndex];
    return NSIntersectionRect([v visibleRect], frame);
}
static NSRect itemFrame(LMNode *item) {
    return currentItem(item) ? visibleFrame(item) : NSZeroRect;
}
static BOOL collectionAvailable(id view) {
    return available(view) && activeWindow([view window]) && !NSIsEmptyRect([view visibleRect]);
}
static NSMenuItem *menuItem(LMNode *item) {
    return isMenu(item->target) && currentItem(item) ?
        [item->target lumenAccessibilityMenuItemAtIndex:item->itemIndex] : nil;
}
static NSString *menuItemShortcut(NSMenuItem *item) {
    if (!item || [item isSeparatorItem] || [item submenu]) return nil;
    SEL act = [item action];
    if (sel_isEqual(act, NSSelectorFromString(@"lumenPasteFromHistory:"))) return @"Super+V";
    if (sel_isEqual(act, NSSelectorFromString(@"lumenQuickInsert:"))) return @"Super+.";
    if (sel_isEqual(act, NSSelectorFromString(@"lumenShowActions:"))) return @"Super+/";
    NSString *key = [item keyEquivalent];
    if ([key length] != 1) return nil;
    unichar ch = [key characterAtIndex:0];
    if (ch < 33 || ch > 126) return nil;
    NSUInteger flags = [item keyEquivalentModifierMask];
    BOOL shift = (flags & NSShiftKeyMask) != 0 || ![key isEqual:[key lowercaseString]];
    BOOL alt = (flags & NSAlternateKeyMask) != 0;
    NSMutableString *sc = [NSMutableString stringWithString:@"Ctrl+"];
    if (alt) [sc appendString:@"Alt+"];
    if (shift) [sc appendString:@"Shift+"];
    [sc appendString:[key uppercaseString]];
    return sc;
}
static BOOL itemEnabled(LMNode *item) {
    return enabled(item->target) && (!isMenu(item->target) || [menuItem(item) isEnabled]);
}
static BOOL setIndexes(LMCollection *c, NSIndexSet *indexes) {
    id v = c->node.target;
    used(v);
    if (!collectionAvailable(v) || !currentModel(c) ||
        ([indexes count] && [indexes lastIndex] >= c->count) ||
        ([indexes count] > 1 && !multiple(v))) return NO;
    scheduleUpdate();
    if (c->ids) return [v lumenAccessibilitySetSelection:indexes];
    id delegate = [v delegate];
    if (![indexes count] && ![v allowsEmptySelection]) return NO;
    if ([delegate respondsToSelector:@selector(selectionShouldChangeInTableView:)] &&
        ![delegate selectionShouldChangeInTableView:v]) return NO;
    if ([delegate respondsToSelector:@selector(tableView:shouldSelectRow:)])
        for (NSUInteger i = [indexes firstIndex]; i != NSNotFound; i = [indexes indexGreaterThanIndex:i])
            if (![delegate tableView:v shouldSelectRow:i]) return NO;
    [v selectRowIndexes:indexes byExtendingSelection:NO];
    return [[v selectedRowIndexes] isEqual:indexes];
}
static BOOL itemCommand(LMNode *item, BOOL activate) {
    id v = item->target;
    if (!collectionAvailable(v) || !currentItem(item)) return NO;
    NSInteger i = item->itemIndex;
    if (!itemEnabled(item) || (activate && NSIsEmptyRect(visibleFrame(item)))) return NO;
    used(v);
    scheduleUpdate();
    if (activate) return [v lumenAccessibilityActivateAtIndex:i];
    if (customCollection(v)) return [v lumenAccessibilityFocusAtIndex:i];
    if (![[v window] makeFirstResponder:v] || !currentItem(item)) return NO;
    if ([v selectedRow] != i && !setIndexes((LMCollection *)item->parent, [NSIndexSet indexSetWithIndex:i]))
        return NO;
    if (!currentItem(item)) return NO;
    [v scrollRowToVisible:i];
    return YES;
}

static void updateItem(LMCollection *c, LMNode *item) {
    id v = item->target;
    NSInteger i = item->itemIndex;
    BOOL grid = c->ids && [v respondsToSelector:@selector(lumenAccessibilityIsGrid)] && [v lumenAccessibilityIsGrid];
    NSMenuItem *command = menuItem(item);
    if (isMenu(v)) {
        NSString *shortcut = menuItemShortcut(command);
        if (shortcut != item->snapshot && ![item->snapshot isEqual:shortcut]) {
            [item->snapshot release];
            item->snapshot = [shortcut copy];
        }
    }
    BOOL checked = [command state] == NSOnState;
    AtkRole role = !c->ids ? ATK_ROLE_TABLE_ROW : checked ? ATK_ROLE_CHECK_MENU_ITEM :
                   isMenu(v) ? ATK_ROLE_MENU_ITEM : grid ? ATK_ROLE_ICON : ATK_ROLE_LIST_ITEM;
    if (atk_object_get_role(ATK_OBJECT(item)) != role) atk_object_set_role(ATK_OBJECT(item), role);
    describe(item, c->ids ? [v lumenAccessibilityLabelAtIndex:i] : item->snapshot, nil);
    BOOL active = itemEnabled(item);
    state(item, ATK_STATE_CHECKABLE, checked);
    state(item, ATK_STATE_CHECKED, checked);
    state(item, ATK_STATE_HAS_POPUP, [command submenu] != nil);
    state(item, ATK_STATE_ENABLED, active);
    state(item, ATK_STATE_SENSITIVE, active);
    state(item, ATK_STATE_VISIBLE, YES);
    state(item, ATK_STATE_SHOWING, !NSIsEmptyRect(visibleFrame(item)));
    state(item, ATK_STATE_FOCUSABLE, active);
    state(item, ATK_STATE_SELECTABLE, active);
    state(item, ATK_STATE_SELECTED, [c->selection containsIndex:i]);
}
static LMNode *itemAt(LMCollection *c, gint i) {
    if (i < 0 || i >= c->count) return NULL;
    LMNode *item = g_hash_table_lookup(c->items, GINT_TO_POINTER(i));
    if (item) return item;
    if (!currentModel(c)) return NULL;
    id v = c->node.target;
    item = g_object_new(c->ids ? lm_press_node_get_type() : lm_node_get_type(), NULL);
    item->target = [v retain];
    item->parent = &c->node;
    item->itemIndex = i;
    if (!c->ids) item->snapshot = [tableLabel(v, i) copy];
    g_hash_table_insert(c->items, GINT_TO_POINTER(i), item);
    updateItem(c, item);
    return item;
}
static void updateCollection(LMCollection *c) {
    LMNode *node = &c->node;
    id v = node->target;
    NSArray *ids = customCollection(v) ? ([v lumenAccessibilityItemIDs] ?: [NSArray array]) : nil;
    NSInteger count = ids ? [ids count] : [v numberOfRows];
    BOOL changed = count != c->count || (ids && ids != c->ids && ![ids isEqualToArray:c->ids]);
    // Ambiguous identities cannot safely be targeted. Wait for a valid snapshot.
    NSMutableDictionary *positions = nil;
    if (changed && ids) {
        positions = [NSMutableDictionary dictionaryWithCapacity:count];
        for (NSInteger i = 0; i < count; i++) {
            id key = [ids objectAtIndex:i];
            if (![key isKindOfClass:[NSString class]] || [positions objectForKey:key]) {
                ids = [NSArray array];
                count = 0;
                [positions removeAllObjects];
                break;
            }
            [positions setObject:[NSNumber numberWithInteger:i] forKey:key];
        }
    }
    NSIndexSet *selection = selectedIndexes(v);
    if (![selection count] || [selection lastIndex] >= count) selection = [NSIndexSet indexSet];
    BOOL selectionChanged = ![c->selection isEqual:selection];
    if (selectionChanged) {
        [c->selection release];
        c->selection = [selection copy];
    }
    BOOL menu = isMenu(v);
    state(node, ATK_STATE_MANAGES_DESCENDANTS, !menu);
    state(node, ATK_STATE_MULTISELECTABLE, multiple(v));

    // Reindex once per new ordering. A move keeps the original object and
    // focus. Missing IDs and changed unkeyed rows retire their old handles.
    GHashTable *moved = positions ? g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL, g_object_unref) : NULL;
    GHashTableIter iter;
    gpointer value;
    g_hash_table_iter_init(&iter, c->items);
    while (g_hash_table_iter_next(&iter, NULL, &value)) {
        LMNode *item = value;
        if (positions) {
            NSNumber *index = [positions objectForKey:[c->ids objectAtIndex:item->itemIndex]];
            if (index) {
                item->itemIndex = [index intValue];
                g_hash_table_iter_steal(&iter);
                g_hash_table_insert(moved, GINT_TO_POINTER(item->itemIndex), item);
                continue;
            }
        } else if (ids || currentItem(item)) continue;
        detach(item);
        g_hash_table_iter_remove(&iter);
        changed = YES;
    }
    if (moved) {
        g_hash_table_unref(c->items);
        c->items = moved;
    }
    if (ids != c->ids) {
        [c->ids release];
        c->ids = [ids copy];
    }
    c->count = count;
    g_hash_table_iter_init(&iter, c->items);
    while (g_hash_table_iter_next(&iter, NULL, &value)) updateItem(c, value);
    // An open menu borrows the keyboard from the view that opened it.
    if (menu ? activeWindow([v window]) : nextFocus == node) {
        NSUInteger i = ids ? [v lumenAccessibilityFocusIndex] : (NSUInteger)[v selectedRow];
        if (i < count) nextFocus = itemAt(c, i) ?: nextFocus;
        else if (menu && !(nextFocus && nextFocus->itemIndex >= 0 && isMenu(nextFocus->target)))
            nextFocus = node;
    }
    if (changed) g_signal_emit_by_name(c, "visible-data-changed");
    if (selectionChanged || (changed && [selection count])) g_signal_emit_by_name(c, "selection-changed");
}

static gint selectedCount(AtkSelection *s) { return [((LMCollection *)s)->selection count]; }
static gboolean isSelected(AtkSelection *s, gint i) {
    return i >= 0 && i < ((LMCollection *)s)->count && [((LMCollection *)s)->selection containsIndex:i];
}
// ATK uses an ordinal within the selection for ref/remove, but an absolute
// child index for add/is_selected.
static NSUInteger selectedIndex(NSIndexSet *indexes, gint ordinal) {
    if (ordinal < 0 || ordinal >= [indexes count]) return NSNotFound;
    NSUInteger i = [indexes firstIndex];
    while (ordinal--) i = [indexes indexGreaterThanIndex:i];
    return i;
}
static AtkObject *selectedChild(AtkSelection *s, gint ordinal) {
    LMCollection *c = (LMCollection *)s;
    NSUInteger i = selectedIndex(c->selection, ordinal);
    return i < c->count ? childAt(ATK_OBJECT(s), i) : NULL;
}
static gboolean selectChild(AtkSelection *s, gint i) {
    LMCollection *c = (LMCollection *)s;
    if (i < 0 || i >= c->count) return FALSE;
    id v = c->node.target;
    NSMutableIndexSet *set = [NSMutableIndexSet indexSet];
    if (multiple(v)) [set addIndexes:selectedIndexes(v)];
    [set addIndex:i];
    return setIndexes(c, set);
}
static gboolean removeChildSelection(AtkSelection *s, gint ordinal) {
    LMCollection *c = (LMCollection *)s;
    NSMutableIndexSet *set = [[selectedIndexes(c->node.target) mutableCopy] autorelease];
    NSUInteger i = selectedIndex(set, ordinal);
    if (i == NSNotFound) return FALSE;
    [set removeIndex:i];
    return setIndexes(c, set);
}
static gboolean clearSelected(AtkSelection *s) {
    return setIndexes((LMCollection *)s, [NSIndexSet indexSet]);
}
static gboolean selectAllChildren(AtkSelection *s) {
    LMCollection *c = (LMCollection *)s;
    return multiple(c->node.target) && setIndexes(c, [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, c->count)]);
}
static void selectionInterface(AtkSelectionIface *iface) {
    iface->get_selection_count = selectedCount;
    iface->is_child_selected = isSelected;
    iface->ref_selection = selectedChild;
    iface->add_selection = selectChild;
    iface->remove_selection = removeChildSelection;
    iface->clear_selection = clearSelected;
    iface->select_all_selection = selectAllChildren;
}

static void update(LMNode *node, AtkRole role) {
    id v = node->target;
    if (atk_object_get_role(ATK_OBJECT(node)) != role) atk_object_set_role(ATK_OBJECT(node), role);
    state(node, ATK_STATE_VISIBLE, YES);
    state(node, ATK_STATE_SHOWING, YES);
    if (ATK_IS_WINDOW(node)) {
        describe(node, [v title], [v isDocumentEdited] ? @"Modified" : nil);
        state(node, ATK_STATE_ACTIVE, activeWindow(v));
        state(node, ATK_STATE_MODAL, [NSApp modalWindow] == v);
        return;
    }

    BOOL secret = role == ATK_ROLE_PASSWORD_TEXT;
    NSString *name = nil;
    NSString *help = nil;
    if (secret) {
        // Never export the value, length, selection, help or editor of a password.
        // Which password it is comes from the words beside the field.
        if ([v respondsToSelector:@selector(accessibilityLabel)]) name = [v accessibilityLabel];
        if (![name length]) name = @"Password";
    } else {
        if ([v respondsToSelector:@selector(accessibilityLabel)]) name = [v accessibilityLabel];
        if (![name length] && [v isKindOfClass:[NSButton class]]) name = [v title];
        if (![name length] && role == ATK_ROLE_LABEL) name = [v stringValue];
        if (![name length] && role == ATK_ROLE_ENTRY) name = [[v cell] placeholderString];
        if (![name length]) name = [v toolTip];
        if (![name length] && role == ATK_ROLE_TEXT) name = [[v window] title];
        if ([v respondsToSelector:@selector(accessibilityHelp)]) help = [v accessibilityHelp];
        if (!ATK_IS_SELECTION(node) && ![help length] && [v respondsToSelector:@selector(accessibilityValue)])
            help = [[v accessibilityValue] description];
        if (![help length] && ![name isEqual:[v toolTip]]) help = [v toolTip];
    }
    BOOL announce = role == ATK_ROLE_STATUSBAR && [name length] &&
        g_strcmp0(atk_object_get_name(ATK_OBJECT(node)), [name UTF8String]);
    describe(node, name, help);
    if (announce) g_signal_emit_by_name(node, "visible-data-changed");
    BOOL active = enabled(v);
    if (role == ATK_ROLE_DIALOG) state(node, ATK_STATE_MODAL, YES);
    state(node, ATK_STATE_ENABLED, active);
    state(node, ATK_STATE_SENSITIVE, active);
    if ([v respondsToSelector:@selector(accessibilitySelected)]) {
        state(node, ATK_STATE_SELECTABLE, YES);
        state(node, ATK_STATE_SELECTED, [v accessibilitySelected]);
    }
    if ([v respondsToSelector:@selector(accessibilityExpanded)]) {
        state(node, ATK_STATE_EXPANDABLE, YES);
        state(node, ATK_STATE_EXPANDED, [v accessibilityExpanded]);
    }
    if ([v respondsToSelector:@selector(accessibilityRequired)])
        state(node, ATK_STATE_REQUIRED, [v accessibilityRequired]);
    if (role == ATK_ROLE_TOGGLE_BUTTON || role == ATK_ROLE_CHECK_BOX || role == ATK_ROLE_RADIO_BUTTON) {
        state(node, ATK_STATE_CHECKABLE, YES);
        state(node, ATK_STATE_CHECKED, [v state] == NSOnState);
    }
    if (secret || ATK_IS_TEXT(node)) state(node, ATK_STATE_EDITABLE, [v isEditable]);
    if (ATK_IS_TEXT(node)) {
        state(node, ATK_STATE_SELECTABLE_TEXT, [v isSelectable]);
        state(node, ATK_STATE_MULTI_LINE, role == ATK_ROLE_TEXT);
        state(node, ATK_STATE_SINGLE_LINE, role == ATK_ROLE_ENTRY);
        updateText(node);
    }
    NSWindow *window = [v window];
    id first = [window firstResponder];
    BOOL focused = activeWindow(window) && first && (first == v ||
                   ([v isKindOfClass:[NSControl class]] && [v currentEditor] == first));
    state(node, ATK_STATE_FOCUSABLE, active && (focused || [v acceptsFirstResponder]));
    if (focused) nextFocus = node;
}

static void detach(LMNode *node) {
    if (focusedNode == node) focusedNode = NULL;
    state(node, ATK_STATE_FOCUSED, NO);
    state(node, ATK_STATE_ACTIVE, NO);
    if (ATK_IS_SELECTION(node)) {
        LMCollection *c = (LMCollection *)node;
        GHashTableIter iter;
        gpointer value;
        g_hash_table_iter_init(&iter, c->items);
        while (g_hash_table_iter_next(&iter, NULL, &value)) detach(value);
        g_hash_table_remove_all(c->items);
        c->count = 0;
        [c->ids release]; c->ids = nil;
        [c->selection release]; c->selection = nil;
    }
    if (node->itemIndex >= 0) describe(node, nil, nil);
    if (ATK_IS_WINDOW(node)) g_signal_emit_by_name(node, "destroy");
    for (guint i = 0; i < node->children->len; i++) detach(node->children->pdata[i]);
    g_ptr_array_set_size(node->children, 0);
    node->parent = NULL;
    [node->target release];
    node->target = nil;
    [node->snapshot release];
    node->snapshot = nil;
    g_clear_pointer(&node->characters, g_free);
    node->length = node->start = node->end = node->caret = 0;
    atk_state_set_clear_states(node->states);
    state(node, ATK_STATE_DEFUNCT, YES);
}

// Reconcile by object identity. Omit layout wrappers, field editors and
// internal subviews of controls. Keep named groups and their real children.
static void collect(NSView *view, NSMutableArray *items) {
    if (!view || [view isHidden] || ([view isKindOfClass:[NSText class]] && [(NSText *)view isFieldEditor])) return;
    if (roleFor(view) != ATK_ROLE_UNKNOWN) {
        [items addObject:view];
        return;
    }
    for (NSView *child in [view subviews]) collect(child, items);
}
static void reconcile(LMNode *parent, NSArray *items) {
    GPtrArray *children = parent->children;
    gint offset = virtualCount(parent);
    guint index = 0;
    for (id item in items) {
        AtkRole role = roleFor(item);
        GType type = typeFor(item, role);
        LMNode *node = NULL;
        for (guint j = index; j < children->len; j++) {
            LMNode *candidate = children->pdata[j];
            if (candidate->target == item && G_OBJECT_TYPE(candidate) == type) {
                node = candidate;
                if (j != index) {
                    g_ptr_array_steal_index(children, j);
                    g_signal_emit_by_name(parent, "children-changed::remove", offset + j, node);
                    g_ptr_array_insert(children, index, node);
                    g_signal_emit_by_name(parent, "children-changed::add", offset + index, node);
                }
                break;
            }
        }
        BOOL fresh = !node;
        if (fresh) {
            node = g_object_new(type, NULL);
            node->target = [item retain];
            node->parent = parent;
            g_ptr_array_insert(children, index, node);
        }
        update(node, role);
        if (ATK_IS_SELECTION(node)) updateCollection((LMCollection *)node);
        if (ATK_IS_WINDOW(node) || role == ATK_ROLE_LIST_BOX || role == ATK_ROLE_PANEL || role == ATK_ROLE_DIALOG) {
            NSMutableArray *descendants = [NSMutableArray array];
            if (ATK_IS_WINDOW(node)) {
                NSView *sheet = activeSheet(item);
                collect(sheet ?: [item contentView], descendants);
                if (sheet) collect(openMenu(item), descendants);
            }
            else for (NSView *child in [item subviews]) collect(child, descendants);
            reconcile(node, descendants);
        }
        if (fresh) {
            g_signal_emit_by_name(parent, "children-changed::add", offset + index, node);
            if (ATK_IS_WINDOW(node)) g_signal_emit_by_name(node, "create");
        }
        index++;
    }
    while (children->len > index) {
        LMNode *node = g_ptr_array_steal_index(children, children->len-1);
        g_signal_emit_by_name(parent, "children-changed::remove", offset + children->len, node);
        detach(node);
        g_object_unref(node);
    }
}

static AtkObject *application(void) { return ATK_OBJECT(root); }
static const char *toolkit(void) { return "GNUstep"; }
static const char *version(void) { return G_STRINGIFY(GNUSTEP_GUI_VERSION); }

@interface LumenAccessibility : NSObject <RunLoopEvents> {
    GMainContext *context;
    NSMutableSet *watched;
    NSArray *modes;
    NSTimer *timer;
    BOOL dirty;
}
- (void)changed:(NSNotification *)notification;
- (void)update;
- (void)refresh;
- (void)pump:(NSTimer *)sender;
@end
static LumenAccessibility *bridge;
static void scheduleUpdate(void) { [bridge changed:nil]; }

// ATK first asks for children when a client attaches and the bridge
// builds its cache. Until then, avoid traversing views or copying documents.
static void ensureTree(void) {
    if (treeRequested || !bridge) return;
    treeRequested = YES;
    [bridge refresh];
}

@implementation LumenAccessibility
// GNUstep keeps the last key window when the compositor gives another
// process the keyboard. Respect the actual Wayland keyboard enter/leave.
+ (void)inputEvent:(NSEvent *)event {
    if (event && getenv("LUMEN_NATIVE"))
        focusedWindow = [event subtype] == GSAppKitWindowFocusIn ? [event windowNumber] : 0;
    scheduleUpdate();
}
+ (void)start {
    if (root || atk_get_root() || (getenv("NO_AT_BRIDGE") && atoi(getenv("NO_AT_BRIDGE")) == 1)) return;
    root = g_object_new(lm_node_get_type(), NULL);
    atk_object_set_role(application(), ATK_ROLE_APPLICATION);
    NSString *name = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"ApplicationName"];
    describe(root, name ?: [[NSProcessInfo processInfo] processName], nil);
    AtkUtilClass *util = g_type_class_ref(ATK_TYPE_UTIL);
    AtkUtilClass previous = *util;
    util->get_root = application;
    util->get_toolkit_name = toolkit;
    util->get_toolkit_version = version;
    if (atk_bridge_adaptor_init(NULL, NULL)) {
        util->get_root = previous.get_root;
        util->get_toolkit_name = previous.get_toolkit_name;
        util->get_toolkit_version = previous.get_toolkit_version;
        g_clear_object(&root);
        return;
    }
    bridge = [self new];
    bridge->context = g_main_context_new();
    atk_bridge_set_event_context(bridge->context);
    bridge->watched = [NSMutableSet new];
    bridge->modes = [[NSArray alloc] initWithObjects:NSDefaultRunLoopMode, NSModalPanelRunLoopMode, nil];
    bridge->dirty = YES;
    [bridge pump:nil];
    for (NSString *notification in [NSArray arrayWithObjects:NSWindowDidUpdateNotification,
            NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification, NSWindowWillCloseNotification,
            NSTextDidChangeNotification, NSTextViewDidChangeSelectionNotification,
            NSTableViewSelectionDidChangeNotification, LMAccessibilityCollectionChangedNotification, nil])
        [[NSNotificationCenter defaultCenter] addObserver:bridge selector:@selector(changed:) name:notification object:nil];
}
- (void)changed:(NSNotification *)notification {
    if (dirty) return;
    dirty = YES;
    [self performSelector:@selector(update) withObject:nil afterDelay:0 inModes:modes];
}
// What a refresh tells a reader can leave something to send or to wait for.
- (void)update {
    [self refresh];
    if (treeRequested) [self pump:nil];
}
- (void)refresh {
    if (!dirty) return;
    dirty = NO;
    NSMutableArray *windows = [NSMutableArray array];
    for (NSWindow *window in [NSApp windows])
        if ([window isVisible] && ([window canBecomeKeyWindow] ||
            [[window contentView] respondsToSelector:@selector(lumenAccessibilityPanel)]) &&
            ![window isKindOfClass:NSClassFromString(@"NSMenuPanel")]) [windows addObject:window];
    // Report loss before gain, regardless of the direction of Tab traversal.
    nextFocus = NULL;
    reconcile(root, windows);
    if (nextFocus != focusedNode) {
        if (focusedNode) state(focusedNode, ATK_STATE_FOCUSED, NO);
        focusedNode = nextFocus;
        if (focusedNode) {
            state(focusedNode, ATK_STATE_FOCUSED, YES);
            if (focusedNode->itemIndex >= 0 && !isMenu(focusedNode->target))
                g_signal_emit_by_name(focusedNode->parent, "active-descendant-changed", focusedNode);
        }
    }
}
// A reader can open a direct connection after registration. Watch the
// bridge's own GLib descriptors, including new peers, on the AppKit thread.
// The timer is for GLib's own timeouts, of which it says when the next is due,
// and for what is left of a burst of requests. Every app has this bridge, so
// at rest it must not wake up, with a reader or without: the descriptors say
// when one asks something, and changed: when there is something to tell it.
- (void)wakeEvery:(NSTimeInterval)seconds {
    if (timer && [timer timeInterval] == seconds) return;
    [timer invalidate];
    timer = [NSTimer timerWithTimeInterval:seconds target:self selector:@selector(pump:) userInfo:nil repeats:YES];
    for (NSString *mode in modes) [[NSRunLoop currentRunLoop] addTimer:timer forMode:mode];
}
- (void)pump:(NSTimer *)sender {
    if (treeRequested) [self refresh];
    for (int i = 0; i < 32 && g_main_context_iteration(context, FALSE); i++) {}
    if (!g_main_context_acquire(context)) return;
    gint timeout, capacity = 8, count;
    GPollFD *fds = g_new(GPollFD, capacity);
    g_main_context_prepare(context, NULL);
    while ((count = g_main_context_query(context, G_MAXINT, &timeout, fds, capacity)) > capacity) {
        capacity = count;
        fds = g_renew(GPollFD, fds, capacity);
    }
    g_main_context_release(context);
    NSMutableSet *next = [NSMutableSet set];
    NSRunLoop *loop = [NSRunLoop currentRunLoop];
    NSTimeInterval wait = timeout < 0 ? 10 : MAX(.01, MIN(10, timeout / 1000.));
    for (int i = 0; i < count; i++) {
        if (fds[i].events & G_IO_OUT) wait = MIN(wait, .1);
        if (!(fds[i].events & G_IO_IN)) continue;
        NSNumber *fd = [NSNumber numberWithInt:fds[i].fd];
        [next addObject:fd];
        if (![watched containsObject:fd])
            for (NSString *mode in modes)
                [loop addEvent:(void *)(intptr_t)fds[i].fd type:ET_RDESC watcher:self forMode:mode];
    }
    g_free(fds);
    [watched minusSet:next];
    for (NSNumber *fd in watched)
        for (NSString *mode in modes)
            [loop removeEvent:(void *)(intptr_t)[fd intValue] type:ET_RDESC forMode:mode all:NO];
    [watched setSet:next];
    [self wakeEvery:wait];
}
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    [self pump:nil];
}
@end
