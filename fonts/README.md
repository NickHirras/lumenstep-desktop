# Lumen Fonts (`LumenFonts`)

Modernized GNUstep Font Manager for LumenStep Desktop, built in Objective-C with GNUstep AppKit, `LumenKit`, native Wayland (`libgnustep-wayland`), unified header (`LumenHeader`), and global menu export (`LumenMenus`).

## Features

- **Real Installed Font Catalog**: Discovers system and user font families and styles via `fontconfig` (`fc-list`) and renders live previews via GNUstep AppKit `NSFont` / `NSFontManager`.
- **Live Search & Collections**: Filter instantly across family name, style, foundry, PostScript name, format, and filename, or browse by collection (`All Fonts`, `Favorites`, `User Installed`, `Sans-Serif`, `Serif`, `Monospace`, `Display`).
- **Four Preview & Inspection Modes**:
  - **Specimen**: Editable custom preview text with quick presets (`Pangram`, `Alphabet`, `Editorial`, `Code`), interactive point-size slider (`12–68 pt`), character set specimen strip, and optical scale pairing check.
  - **Waterfall**: Multi-size live waterfall (`11 pt` to `56 pt`) of the custom preview text.
  - **Glyph Repertoire**: Clickable Basic Latin + Latin-1 Supplement glyph grid with enlarged preview and Unicode codepoint readout (`U+XXXX`).
  - **Info & Metadata**: Structured metadata via `fc-query` and a bounds-checked OpenType/TrueType SFNT `name` table reader (Family, Style, Full Name, PostScript Name, Format, Weight/Slant/Spacing, Foundry, Version, Glyph Coverage, Scope, File Size, File Path, Supported Locales, Designer, and embedded Copyright/License notice).
- **Persistent Favorites**: Toggle favorites with one click on any family row or in the stage header; persisted cleanly to `$XDG_CONFIG_HOME/lumenstep/fonts-favorites.plist`.
- **Safe User-Only Font Installation & Removal**:
  - Install `.ttf`, `.otf`, or `.ttc` files via the **Install…** button (`NSOpenPanel`), drag-and-drop onto the window, or `-InstallFont <path>` / `openFile:`.
  - Validates regular file bounds (`64 B – 32 MiB`), SFNT magic header bytes, and `fc-query` family recognition before atomically copying into `~/.local/share/fonts/LumenFonts/` (`0644`) and running `fc-cache -f`.
  - Never modifies system font directories; user removal is strictly guarded by canonical `realpath` prefix checks inside `~/.local/share/fonts`.

## Dependencies

All build and runtime dependencies are already present in `localhost/lumen-desktop`:

- **Build**: `gobjc` (GCC Objective-C), `libgnustep-gui-dev`, `gnustep-config`, `kit/LumenKit.h`
- **Runtime**: `libgnustep-gui`, `libgnustep-base`, `libgnustep-wayland` (when running natively on Wayland), `fontconfig` (`fc-list`, `fc-query`, `fc-cache`), `Lumen.theme`, optional `/opt/LumenHeader.bundle` & `/opt/LumenMenus.bundle` inside LumenStep Desktop.

## Build & Run

```bash
bash fonts/build.sh
bash fonts/start -GSBackend libgnustep-wayland
```

`fonts/start` prefers `/opt/LumenFonts.app/LumenFonts` when installed and falls back to `build/fonts/LumenFonts.app/LumenFonts`. Override with `LUMEN_FONTS_APP` or `LUMEN_FONTS_THEME` if needed.

## Verification & Screenshots

```bash
bash fonts/test.sh
```

Builds the isolated Podman image `localhost/lumen-fonts-test:latest` from `localhost/lumen-desktop:latest` and runs a headless native Wayland test session (`DISPLAY` unset, `Xwayland` masked) outputting logs and screenshots to `build/fonts/test-out/`.

## Upstream & Licensing Notes

Upstream Debian `fontmanager.app` (Étoilé FontManager 0.1, BSD-3, 2007) relies on legacy Gorm nibs and minimal `NSFontManager` browsing without fontconfig metadata, waterfall/repertoire views, persistent favorites, or unified Wayland headers. `LumenFonts` is a clean-room modernized Objective-C implementation under **GPL-2.0-or-later** matching the LumenStep repository license (`LICENSING.md`), while preserving the core GNUstep FontManager spirit.

## Desktop Integration Notes (for parent)

- Install bundle: `bash fonts/build.sh && cp -r build/fonts/LumenFonts.app /opt/`
- Recommended `desktop/config/rc.xml` window rule for unified header:
  ```xml
  <windowRule identifier="LumenFonts" title="Fonts">
    <action name="SetDecorations" decorations="border"/>
  </windowRule>
  ```
- Recommended launcher command: `bash fonts/start -GSBackend libgnustep-wayland` (Wayland `app_id`: `LumenFonts`).
