# Lumen themes and reply formatting

## Try a theme

At an empty prompt, press **F6** or enter `/preferences`. Open **Theme** and use the arrows, mouse wheel or a click to select a palette. In a 256-color terminal, the line above the controls previews the gradient. Larger windows also show the Lumen wordmark. A filled circle marks the current choice.

Press **Return** or double-click a theme to choose it. Press **s** or click **Save** to keep the change. **Esc** returns to the previous screen. Leaving Preferences without saving discards the draft.

* **System** uses your desktop accent. **Ocean**, **Violet** and **Amber** shift the gradient around one hue.
* **Aurora** blends green, cyan and purple. **Ember** runs from gold to deep pink. **Orchid** moves from blue through violet to coral. **Lagoon** runs from blue through turquoise to green. **Solstice** blends indigo, pink and gold. These themes also recolor the mountains and their reflection on the welcome screen.
* **Mono** and the `NO_COLOR` environment variable disable color. On terminals with a smaller palette, Lumen uses the terminal’s own colors. The selection arrow, checkboxes and diff markers work without color.

The welcome screen uses a short sunrise animation. In lists the highlight moves immediately, with a brief trail along the left edge. Running jobs animate the tab marker when they refresh. Choose **Motion → Reduced** or start with `LUMEN_REDUCED_MOTION=1 lumen` for a still view. The desktop’s Reduce Motion setting takes precedence.

## Read a reply

Lumen formats headings, emphasis, inline code, task lists, quotes, links and tables in Assistant replies. The destination of a web link stays visible as text. A reply cannot open a link, apply a patch or run a command by itself.

Fenced code keeps its indentation and wraps at the terminal edge. A dotted vertical line marks a continuation. Language tags such as `python`, `sh`, `javascript`, `json` and `sql` help Lumen distinguish comments, strings and keywords. Syntax coloring uses a small line-by-line scanner, so a multiline string or a nested expression may be colored differently from a code editor.

For a change like the one below, ask for a fenced `diff` or `patch` block. The **−** and **+** rows show removals and additions. Lumen highlights the part that changed between corresponding lines.

```diff
-distance = 4.2 + 3.8
+distance = route_length(4.2, 3.8)
```

In a complete Safe Mode reply, press **Ctrl+W** to browse the blocks. **Tab** selects the next block. **/** searches the original text, including formatting marks. **Return** opens a review of a plain-text copy for Editor. **Esc** backs out. Your message draft and the original conversation stay intact.

[Back to the Lumen command guide](console.md)
