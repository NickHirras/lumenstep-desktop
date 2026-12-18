// SPDX-License-Identifier: GPL-2.0-or-later
// AppKit owns the UI. ATK supplies the Linux accessibility interfaces and
// libatk-bridge handles registration, client caches and AT-SPI wire events.
#import <AppKit/AppKit.h>
#include <atk/atk.h>
#include <atk-bridge.h>

@interface NSView (LumenAccessible)
- (NSString *)accessibilityLabel;
- (NSString *)accessibilityHelp;
- (NSString *)accessibilityRole;
- (id)accessibilityValue;
- (BOOL)accessibilityPerformPress;
- (BOOL)accessibilitySelected;
- (BOOL)accessibilityExpanded;
- (BOOL)accessibilityRequired;
@end

// Parents own their children. Keep the reverse link weak, and disconnect
// removed objects immediately, even if an AT-SPI client still references one.
typedef struct LMNode {
    AtkObject base;
    id target;
    struct LMNode *parent;
    GPtrArray *children;
    AtkStateSet *states;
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

static AtkObject *parentOf(AtkObject *obj) { return (AtkObject *)((LMNode *)obj)->parent; }
static gint childCount(AtkObject *obj) {
    if ((LMNode *)obj == root) ensureTree();
    return ((LMNode *)obj)->children->len;
}
static AtkObject *childAt(AtkObject *obj, gint i) {
    if ((LMNode *)obj == root) ensureTree();
    GPtrArray *a = ((LMNode *)obj)->children;
    return i >= 0 && i < a->len ? g_object_ref(a->pdata[i]) : NULL;
}
static gint indexInParent(AtkObject *obj) {
    LMNode *parent = ((LMNode *)obj)->parent;
    guint index;
    return parent && g_ptr_array_find(parent->children, obj, &index) ? (gint)index : -1;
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
static NSView *activeSheet(NSWindow *window) {
    // LumenKit review sheets are child views inside their owner window.
    id responder = [window firstResponder];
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
           (!sheet || [view isDescendantOf:sheet]) &&
           (![NSApp modalWindow] || [NSApp modalWindow] == window) && ![window attachedSheet];
}
static gboolean focus(AtkComponent *component) {
    id view = ((LMNode *)component)->target;
    if (![view isKindOfClass:[NSView class]] || !available(view) || !activeWindow([view window])) return FALSE;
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
static gint actions(AtkAction *action) { return ((LMNode *)action)->target ? 1 : 0; }
static const gchar *actionName(AtkAction *action, gint i) { return i == 0 ? "press" : NULL; }
static gboolean press(AtkAction *action, gint i) {
    id view = ((LMNode *)action)->target;
    if (i || !available(view)) return FALSE;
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

static AtkRole roleFor(id view) {
    if ([view isKindOfClass:[NSWindow class]])
        return [view isKindOfClass:[NSPanel class]] ? ATK_ROLE_DIALOG : ATK_ROLE_FRAME;
    if ([view isKindOfClass:[NSSecureTextField class]] ||
        ([view isKindOfClass:[NSControl class]] && [[view cell] isKindOfClass:[NSSecureTextFieldCell class]]))
        return ATK_ROLE_PASSWORD_TEXT;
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
    if ([view isKindOfClass:[NSTableView class]]) return ATK_ROLE_TABLE;
    if ([view respondsToSelector:@selector(accessibilityPerformPress)]) return ATK_ROLE_PUSH_BUTTON;
    if ([view respondsToSelector:@selector(accessibilityRole)] &&
        [[view accessibilityRole] isEqual:NSAccessibilitySheetRole]) return ATK_ROLE_DIALOG;
    if ([view respondsToSelector:@selector(accessibilityLabel)]) return ATK_ROLE_PANEL;
    return ATK_ROLE_UNKNOWN;
}
static GType typeFor(id target, AtkRole role) {
    if ([target isKindOfClass:[NSWindow class]]) return lm_frame_node_get_type();
    if (role == ATK_ROLE_PASSWORD_TEXT) return lm_node_get_type();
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
        name = @"Password";
    } else {
        if ([v respondsToSelector:@selector(accessibilityLabel)]) name = [v accessibilityLabel];
        if (![name length] && [v isKindOfClass:[NSButton class]]) name = [v title];
        if (![name length] && role == ATK_ROLE_LABEL) name = [v stringValue];
        if (![name length] && role == ATK_ROLE_ENTRY) name = [[v cell] placeholderString];
        if (![name length]) name = [v toolTip];
        if (![name length] && role == ATK_ROLE_TEXT) name = [[v window] title];
        if ([v respondsToSelector:@selector(accessibilityHelp)]) help = [v accessibilityHelp];
        if (![help length] && [v respondsToSelector:@selector(accessibilityValue)])
            help = [[v accessibilityValue] description];
        if (![help length] && ![name isEqual:[v toolTip]]) help = [v toolTip];
    }
    describe(node, name, help);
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
                    g_signal_emit_by_name(parent, "children-changed::remove", j, node);
                    g_ptr_array_insert(children, index, node);
                    g_signal_emit_by_name(parent, "children-changed::add", index, node);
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
        if (ATK_IS_WINDOW(node) || role == ATK_ROLE_PANEL || role == ATK_ROLE_DIALOG) {
            NSMutableArray *descendants = [NSMutableArray array];
            if (ATK_IS_WINDOW(node)) collect(activeSheet(item) ?: [item contentView], descendants);
            else for (NSView *child in [item subviews]) collect(child, descendants);
            reconcile(node, descendants);
        }
        if (fresh) {
            g_signal_emit_by_name(parent, "children-changed::add", index, node);
            if (ATK_IS_WINDOW(node)) g_signal_emit_by_name(node, "create");
        }
        index++;
    }
    while (children->len > index) {
        LMNode *node = g_ptr_array_steal_index(children, children->len-1);
        g_signal_emit_by_name(parent, "children-changed::remove", children->len, node);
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
    BOOL dirty;
}
- (void)changed:(NSNotification *)notification;
- (void)refresh;
- (void)pump:(NSTimer *)timer;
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
    NSTimer *timer = [NSTimer timerWithTimeInterval:.1 target:bridge selector:@selector(pump:)
                                           userInfo:nil repeats:YES];
    for (NSString *mode in bridge->modes) [[NSRunLoop currentRunLoop] addTimer:timer forMode:mode];
    for (NSString *notification in [NSArray arrayWithObjects:NSWindowDidUpdateNotification,
            NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification, NSWindowWillCloseNotification,
            NSTextDidChangeNotification, NSTextViewDidChangeSelectionNotification, nil])
        [[NSNotificationCenter defaultCenter] addObserver:bridge selector:@selector(changed:) name:notification object:nil];
}
- (void)changed:(NSNotification *)notification {
    if (dirty) return;
    dirty = YES;
    [self performSelector:@selector(refresh) withObject:nil afterDelay:0];
}
- (void)refresh {
    if (!dirty) return;
    dirty = NO;
    NSMutableArray *windows = [NSMutableArray array];
    for (NSWindow *window in [NSApp windows])
        if ([window isVisible] && [window canBecomeKeyWindow] &&
            ![window isKindOfClass:NSClassFromString(@"NSMenuPanel")]) [windows addObject:window];
    // Report loss before gain, regardless of the direction of Tab traversal.
    nextFocus = NULL;
    reconcile(root, windows);
    if (nextFocus != focusedNode) {
        if (focusedNode) state(focusedNode, ATK_STATE_FOCUSED, NO);
        focusedNode = nextFocus;
        if (focusedNode) state(focusedNode, ATK_STATE_FOCUSED, YES);
    }
}
// A reader can open a direct connection after registration. Watch the
// bridge's own GLib descriptors, including new peers, on the AppKit thread.
// The timer services timeouts and provides a fallback during a request burst.
- (void)pump:(NSTimer *)timer {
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
    for (int i = 0; i < count; i++) {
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
}
- (void)receivedEvent:(void *)data type:(RunLoopEventType)type extra:(void *)extra forMode:(NSString *)mode {
    [self pump:nil];
}
@end
