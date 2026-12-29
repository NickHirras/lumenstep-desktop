# Lumen Dictionary

Dictionary is a native GNUstep AppKit reader for local DICT files, adapted from Étoilé DictionaryReader. It opens WordNet and GCIDE directly without a network connection or a dictd service.

![Lumen Dictionary offline definition lookup](../docs/screenshots/tour/dictionary.webp)

Dictionary uses the unified 48-unit header, an `LMRowList` sidebar with hover/press spring washes, a traveling `LMPillMark` mode switcher (`Search · History · Favorites · Links`), dark-mode-safe cross-reference links (`LMConfigureTextViewLinks`), delayed shape-morphing `LMLoadingIndicator` search feedback, and `LMTextAnchor` zoom preservation.

## Look up a word

Press **Ctrl+F** or **Ctrl+L** to search. Choose a dictionary below the field to restrict both matches and definitions. The index loads in the background. Search merges duplicate headwords across sources, ranks exact and prefix matches first and includes substring matches for longer queries with few prefixes. Each row names its sources. Down moves into the results and Return reads a definition. When nothing matches, the list offers the base form of a plural and the words closest in spelling, and Return opens the first. Escape clears the search.

Use **Ctrl+1** for Search, **Ctrl+2** for History and **Ctrl+3** for Favorites. **Ctrl+D** adds or removes the current word and **Ctrl+R** picks a random word. **F6** moves between panes.

Drag the divider to resize the word list. Use its arrow or **Ctrl+B** to fold or reopen it. In a narrow or portrait window, **Browse** and **Read** switch between the list and the definition. Widening the window restores your sidebar choice.

## Read and return

- Click an underlined word, or use Tab and Shift+Tab in the reader and press Return. **Ctrl+4** lists the entry’s cross-references as individually accessible rows. Links stay local and respect the selected dictionary.
- Use **Ctrl++**, **Ctrl+-**, **Ctrl+0**, Ctrl+scroll or pinch over the definition to change reading size. Back (**Ctrl+[**) and Forward (**Ctrl+]**) return to a visit’s source, zoom and passage.
- **Ctrl+C** copies selected text or the current definition when reading without a selection. **Ctrl+Shift+C** copies the headword. **Ctrl+P** (**Dictionary → Print Definition…**) prints the current entry in formatted or plain-text layout.
- History and favorites remain string arrays in `$XDG_CONFIG_HOME/lumenstep/dictionary.plist` (normally under `~/.config`). The optional `reading` record restores the last entry, source, query, pane, zoom and character position. **Go → Clear History…** removes recent lookups and the reading record while retaining favorites. If saving fails, fix the settings folder and press **Ctrl+S** to retry.

## Open a word from elsewhere

`dictionary/start -Define <word>` opens that entry. A running window changes entry in place. A plural or verb form opens its base word when it has no entry of its own, and an unknown word lists the closest matches. The selected dictionary stays unless only another one has the word. **Super+/** uses the same link for **Look Up “word”** and for `define <word>`.

The window answers `org.lumenstep.MCP` on the session bus as `org.lumenstep.dictionary`. `GetContext` returns the pane, dictionary, headword, match count and up to 4 KiB of the definition. `Perform` accepts `open_word` and `lookup`, each with a `word`. `lookup` returns definitions and cross-references and leaves the window, focus and history alone. Both stop while the session is locked. [`desktop/reference_mcp.py`](../desktop/reference_mcp.py) reads the same files for searches that need no window.

## Local sources

Dictionary reads `.index` files paired with dictzip `.dict.dz` or plain `.dict` files. It searches the colon-separated directories in `LUMEN_DICTIONARY_DIRS` first, then `/usr/share/dictd`, `/usr/local/share/dictd` and `~/.local/share/dictd`. A source ID is the index filename without its extension. The first usable copy wins. Reopen Dictionary after installing or repairing files. The bundled eight-word glossary opens when no usable source remains.

## Build, Run, and Test

```bash
# Build inside the Lumen container (outputs build/dictionary/LumenDictionary.app)
bash dictionary/build.sh

# Launch (prefers /opt/LumenDictionary.app/LumenDictionary, falls back to build/dictionary/...)
bash dictionary/start -GSBackend libgnustep-wayland

# Full isolated Podman build (with dict-wn + dict-gcide) + offline unit tests + native Wayland integration & screenshots
bash dictionary/test.sh
```

## Dependencies & Licensing

- Dependencies: see [`deps.txt`](deps.txt) (requires `dict-wn` and `dict-gcide` runtime packages for full offline corpus; `zlib1g-dev` is already present in `localhost/lumen-desktop`).
- Licensing: original LumenStep files are **GPL-2.0-or-later**; adapted `NSScanner+Base64Encoding.{h,m}` and `DefinitionWriter.h` from Étoilé DictionaryReader (`0+20080616+dfsg-3+b2`) retain **GPL-2.0-only**, so the combined `LumenDictionary` binary is distributed under **GPL-2.0-only**. See [`UPSTREAM-COPYRIGHT`](UPSTREAM-COPYRIGHT).

## Verification

The test script builds in Podman, then runs with networking disabled and disposable profiles. It checks both full dictionaries, malformed sources, the bundled glossary, a failed write and retry, native Wayland clipboard contents, keyboard and pointer navigation, live appearance, compact layout, scaling, AT-SPI actions and Orca focus events. Orca runs with speech and braille disabled. Review captures and logs in `build/dictionary/`. It also opens words by flag, launcher and MCP. Set `LUMEN_DICT_TEST_IMAGE` to reuse a prepared test image. Focus events are checked only when that image has Orca. The walkthrough always launches the newly compiled binary.
