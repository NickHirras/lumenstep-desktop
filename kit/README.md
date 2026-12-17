# Building a LumenStep app

Start with the task a person will come back to. Read the [HIG layout rules](../docs/hig/README.md#5-app-layouts), [controls](../docs/hig/controls.md) and [shared workflows](../docs/hig/workflows.md). Pick a walkthrough that would fail if focus, selection or a pending edit were lost. Use it to test the app before and after each change.

## Choose a starting point

* **A small form in code.** In [ProjectCenter](../projectcenter/README.md) choose **New project… → LumenKit form**. Run the reading time calculator. Change the fields, validation and calculation in [AppController.m](../projectcenter/template/Application/AppController.m). The project has no interface archive.
* **A window you can edit visually.** Choose **New visual app…**. Gorm opens the new project's own `Resources/MainMenu.gorm`. Try replacing Sam with Robin. Save in Gorm and run in ProjectCenter with Ctrl+R. Clicking **Greet** should produce “Hello, Robin!” Inspect [the controller](../projectcenter/template/Visual/AppController.m) and its [outlets](../projectcenter/template/Visual/AppController.h). Gorm owns geometry and connections for these objects. Don't rebuild those views on launch.
* **A collection or document.** Use the layout helper below around the app's existing views. Keep one instance of each editor, scroll view and collection. Move the focus out of a pane before hiding it.

The two starters are independent. Gorm edits archived AppKit controls. It cannot reconstruct a hierarchy created by Objective-C code. To mix the two, put a plain host view in Gorm, connect an outlet, and add the code-built child in `awakeFromNib`. Only the host is editable on the canvas.

## Component map

| Need | Use | App responsibility |
| --- | --- | --- |
| Live appearance and custom drawing | [LumenKit.h](LumenKit.h) · `LMPaletteCurrent()`, `LMRawColor`, `LMFont`, `LMAppearanceDidChangeNotification` | Resolve semantic roles again when notified. Preserve authored content colors. The older hex mapping helpers support existing apps. |
| Spacing, size, type, palette, time and drag metrics | [LumenTokens.h](LumenTokens.h) | Use named constants. `LMSpace4` means index 4 of the spacing scale. Timings are milliseconds. Convert once at the timer boundary. |
| Pane geometry and inspector mode | [LumenLayout.h](LumenLayout.h) · `LMColumns`, `LMPageInset` | Supply measured minima, compact depth and preferred widths. Implement the visible navigation, keyboard commands, dividers and return path. |
| Labeled text entry and consistent validation | [LumenForm.h](LumenForm.h) and [LumenForm.inc](LumenForm.inc) · `LMForm` | Provide field definitions, synchronous validation and a single submit command. Supply text scale and coarse input with `setTextScale:touch:`. |
| Choice menu within a Wayland surface | [LumenChoice.h](LumenChoice.h) · `LMChoice` | Supply items and target/action. ProjectCenter uses this for template selection. |
| Visual placement in Gorm | [GormPlacement.h](../gorm/src/GormPlacement.h) | Designer-only geometry uses the same generated tokens. Save regular AppKit frames. Keep designer code out of the built app. |
| Existing fixed-size content that needs a scroll fallback | [LumenViewport.h](LumenViewport.h) · `LMViewport` | In-tree only. Prefer reflow for new forms. |
| Shared panels, menus, title bar and native input | [Theme](../theme/Lumen.m), [menus](../desktop/LumenMenus.m), [header](../desktop/LumenHeader.m), [Wayland](../wayland/) | Use AppKit controls and one command target. Let the backend translate shortcuts. |

The [installer](install-headers) lists the public files in `lumenstep-kit-dev`. They live in `/usr/include/LumenStep` in developer installs. In-tree apps can import headers from `kit/`. This is source integration with GNUstep. There is no additional library to link. Import declarations in headers and **import LumenForm.inc in one .m file per executable**. LumenChoice.h also defines classes, so include it in only one implementation file. Avoid compiling duplicate classes into multiple bundles loaded in the same process.

## Declare a form

A controller adopts `LMFormDelegate`. Give the delegate a lifetime at least as long as the form. The form stores a non-owning reference. This example assumes `window` is the app's content window.

```objc
#import <LumenStep/LumenForm.inc>

- (void)buildForm {
    LMForm *form = [[[LMForm alloc] initWithFrame:[[window contentView] bounds]
        title:@"Greeting" action:@"Greet" resultExample:@"Hello, Alexandra!"
        delegate:self] autorelease];
    NSTextField *name = [form addField:@"name" label:@"Name" required:YES value:@"Sam"
        help:@"Use a first name." remedy:@"Enter a name of up to 12 characters."];
    [window setContentView:form];
    [window setInitialFirstResponder:name];
}
- (BOOL)form:(LMForm *)form acceptsValue:(NSString *)value forKey:(NSString *)key {
    return [value length] <= 12;
}
- (void)submitForm:(LMForm *)form {
    [form showResult:[NSString stringWithFormat:@"Hello, %@!", [form stringForKey:@"name"]]];
}
```

Use stable keys independent of translated labels. Empty required fields fail automatically. Blank optional fields skip the delegate. A changed field validates on exit. Submission checks every field, including the live editor, and reveals the first error. The hint reserves enough space for either help or remedy. Provide a representative longest localized result for the result area. Keep longer operations and their retry state in the app. See [New Project](../projectcenter/src/Welcome.m) for a leading choice and secondary actions. Route menu commands through the same `submit:` entry point.

## Lay out panes

```objc
#import <LumenStep/LumenLayout.h>

LMColumnOptions options = {
    .hasNavigation = YES, .hasList = YES, .page = LMDetail,
    .inspector = showProperties, .rtl = rightToLeft,
    .navigationWidth = preferredSidebar, .listWidth = preferredList
};
LMLayout layout = LMColumns([self bounds], options);
[reader setHidden:NSIsEmptyRect(layout.detail)];
if (!NSIsEmptyRect(layout.detail)) [reader setFrame:layout.detail];
```

Use inner content bounds after permanent chrome. Set `page` to the current compact destination. Zero-valued width preferences choose defaults. Omit the list for Files, or both side panes for a document. Apply the returned rectangles to the existing views. The owner supplies a Folders button or Back command, and Close or Escape for overlays. Grow `navigationMin`, `listMin` and `detailMin` for measured text. Persist only user adjustments. Resizing the window must never change selection or replace a preferred width.

## Test and adopt incrementally

1. Change [tokens.json](../docs/hig/tokens.json) first for a new shared dimension. Run `python3 kit/tokens.py` and commit the generated header with the source. Extend the generator explicitly for new token types. Older palette and shell code still needs migration.
2. Run `./lumen kit-test`. This checks token drift, stages the public headers, compiles two clients and exercises a disposable display. Inspect `build/kit/` for validation, recovery and compact dark captures. `./lumen test` runs these checks and the existing gallery.
3. Run `projectcenter/run test` for either template or the designer handoff. See [ProjectCenter setup](../projectcenter/README.md#build-start-and-test). Run the affected app's own command and [HIG acceptance cases](../docs/hig/README.md#acceptance-tests). Test on Wayland, including keyboard focus and accessible names. Exercise a second consumer for shared changes.
4. When converting an existing app, record a baseline, move one interaction at a time, and remove its old implementation after parity checks. Keep app state and commands stable. Follow the app from its launcher through container builds and Debian packages. Extend [install-headers](install-headers) when adding public includes.

**Coverage limits.** The lifetime probe checks repeated form teardown. It is not a general leak detector. The layout helper computes rectangles only. There is no shared document writer, recovery store, job queue or cancellation service yet. Follow the [recovery contract](../docs/hig/README.md#6-save-and-resume) and [job rules](../docs/hig/workflows.md#jobs-and-partial-completion) for those features. Form validation does not authorize writes, resolve conflicts or provide draft recovery.
