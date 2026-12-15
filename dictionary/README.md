# Lumen Dictionary

A modern offline native GNUstep AppKit dictionary for LumenStep, adapting GNUstep Étoilé **DictionaryReader** (`dictionaryreader.app`) with fast direct `.dict.dz` (dictzip) local reading, live prefix/substring search, clickable cross-references, history navigation, persistent favorites, global menus, and a LumenKit unified-header interface on native Wayland.

## Features

- **100% Offline Local Dictionaries**: reads Debian RFC 2229 DICT databases directly from `/usr/share/dictd/*.index` + `*.dict.dz` (random-access `zlib` dictzip decompression, no `dictd` daemon or network required) as well as plain uncompressed `.dict` files. Tested with Debian `dict-wn` (Princeton WordNet 3.0 — 147,311 entries) and `dict-gcide` (GNU Collaborative International Dictionary of English — 203,645 entries), totaling **350,956 indexed offline entries**. Includes a small bundled fallback glossary if no system DICT packages are installed yet.
- **Instant Search & Filtering**: live prefix search across all loaded dictionaries with automatic deduplication, source badges (`WN`, `GCIDE`), substring fallback matching, and one-click filtering by dictionary (`All`, `WordNet`, `GCIDE`, etc.).
- **Rich Reading Experience & Cross-References**: color-coded part-of-speech markers (`NOUN`, `VERB`, `ADJ`, `ADV`), clean quotations, zoomable text (`Ctrl++` / `Ctrl+-` / `Ctrl+0`), and clickable `{cross-reference}` links that jump straight to referenced entries.
- **History & Favorites**: Back (`Ctrl+[`) / Forward (`Ctrl+]`) navigation stack, Search / History / Favorites sidebar tabs (`Ctrl+1` / `Ctrl+2` / `Ctrl+3`), star toggle (`Ctrl+D`), random word explorer (`Ctrl+R`), Wayland clipboard copy (`Ctrl+C` definition, `Ctrl+Shift+C` headword), persisted to `~/.config/lumenstep/dictionary.plist`.
- **LumenStep Integration**: uses `../kit/LumenKit.h`, attaches `/opt/LumenHeader.bundle` when `LUMEN_DESKTOP` is set, exports its full `NSMenu` over DBusMenu via `/opt/LumenMenus.bundle`, and runs natively on `-GSBackend libgnustep-wayland`.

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

## Parent Desktop Integration Notes

When integrating into the shared desktop session (not edited by this directory):
1. Install `dict-wn` and `dict-gcide` (or chosen Debian `dict-*` packages) and copy/build `dictionary` into `/opt/LumenDictionary.app` in `desktop/Containerfile`.
2. Add `<windowRule identifier="LumenDictionary" title="Dictionary"><action name="SetDecorations" decorations="border"/></windowRule>` to `desktop/config/rc.xml`.
3. Register `LumenDictionary` in `desktop/shell.py` launcher/dock and list Étoilé DictionaryReader + `dict-wn`/`dict-gcide` in `LICENSING.md`.
