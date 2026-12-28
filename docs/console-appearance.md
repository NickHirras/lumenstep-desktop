# Lumen themes and reply formatting

## Try a theme

Enter **`/themes`** to open the gallery. Move with **↑** and **↓**, scroll the mouse wheel or click a theme. **❯** points to the preview and **●** marks your current choice. Press **Return** or double-click a theme to apply and save it. **Esc** leaves your settings unchanged.

To try a theme alongside other settings, press **F6** at an empty prompt or enter `/preferences` and open **Theme**. Here **Return** or a double-click updates your draft. Press **s** or click **Save** to keep the changes. **Esc** goes back one level. Leaving Preferences without saving discards the draft. You can also assign `/themes` to a function key.

The preview shows a selection and a sample progress bar. Wider terminals also show the welcome picture in the theme’s colors and example jobs. These examples use local sample data and never start a job. A 256-color terminal shows a gradient beside each palette.

* **System** uses your desktop accent. **Ocean**, **Violet** and **Amber** shift the gradient around one hue.
* **Aurora** blends green, cyan and purple. **Ember** runs from gold to deep pink. **Orchid** moves from blue through violet to coral. **Lagoon** runs from blue through turquoise to green. **Solstice** blends indigo, pink and gold. Every theme also colors the charts, meters and the lake and mountains on the welcome screen.
* **Meadow** shifts from mint to lemon. **Glacier** pairs icy cyan with indigo.
* **Mono** uses the terminal’s ink. You can still preview another palette in the gallery. Set `NO_COLOR` to suppress color even in previews. Pictures and gradients use 24-bit color where the terminal announces it with `COLORTERM`, and a weave of the two nearest of 256 colors elsewhere. On terminals with a smaller palette, Lumen uses the terminal’s own colors. The selection arrow, checkboxes and diff markers work without color.

## Follow work in progress

Open `/center` to check jobs. When the desktop reports a percentage, Lumen shows the number and adds a bar where space permits. Streams with an unknown total show a traveling highlight as updates arrive. In **Activity**, **✓ Completed** and **× Failed** distinguish the outcomes of builds. **!** draws attention to a partial result or a question that needs your answer.

The welcome screen shows a lake at the current hour, in paler colors on a light terminal. The sun or moon comes up as it opens, then the picture is still until the next hour. [Home](console-home.md), the theme preview and the SSH greeting show the same view. It grows with the terminal. A glint crosses the rule when a view opens. In lists the highlight moves immediately, with a brief trail along the left edge. Choose **Motion → Reduced** or start with `LUMEN_REDUCED_MOTION=1 lumen` for a still view. The desktop’s Reduce Motion setting takes precedence. Counts, selection and results remain visible.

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
